mock_provider "azuread" {}
mock_provider "random" {}
mock_provider "azurerm" {
  mock_data "azurerm_client_config" {
    defaults = {
      tenant_id = "12345678-1234-1234-1234-123456789012"
      object_id = "12345678-1234-1234-1234-123456789013"
    }
  }
}
mock_provider "aws" {
  mock_data "aws_apigatewayv2_apis" {
    defaults = { ids = ["demoapi123"] }
  }
  mock_data "aws_caller_identity" {
    defaults = { account_id = "123456789012" }
  }
  mock_resource "aws_s3_bucket" {
    override_during = plan
    defaults        = { arn = "arn:aws:s3:::demo-state-bucket" }
  }
}

variables {
  project                    = "demo"
  github_repository          = "team@123/documents@456"
  existing_oidc_provider_arn = "arn:aws:iam::123456789012:oidc-provider/token.actions.githubusercontent.com"
}

run "separate_pull_request_and_main" {
  command = plan

  assert {
    condition = alltrue([
      for role, suffix in { plan = "pull_request", deploy = "ref:refs/heads/main" } :
      azurerm_federated_identity_credential.github[role].subject == "repo:team@123/documents@456:${suffix}" &&
      jsondecode(aws_iam_role.github[role].assume_role_policy).Statement[0].Condition.StringEquals["token.actions.githubusercontent.com:sub"] == "repo:team@123/documents@456:${suffix}"
    ])
    error_message = "Only the main branch should be able to assume the deployment identities."
  }

  assert {
    condition = alltrue([
      for statement in jsondecode(aws_iam_role_policy.plan["plan"].policy).Statement :
      !strcontains(jsonencode(statement), "secretsmanager:GetSecretValue") &&
      (!strcontains(jsonencode(statement.Action), "s3:PutObject") || statement.Resource == "arn:aws:s3:::demo-state-bucket/app/terraform.tfstate.tflock")
    ])
    error_message = "Plans may write only the app state lock and must never retrieve the table credential."
  }
}

run "managed_runtime" {
  command = plan
  assert {
    condition = (
      !azurerm_storage_account.functions.allow_nested_items_to_be_public &&
      !azurerm_storage_account.functions.shared_access_key_enabled &&
      azurerm_storage_container.functions["uploads"].container_access_type == "private" &&
      azurerm_storage_queue.jobs.name == "word-counts" &&
      azurerm_key_vault.runtime.rbac_authorization_enabled &&
      azurerm_key_vault_secret.signing.name == "queue-signing-key" &&
      azurerm_resource_group.functions.location == "swedencentral"
    )
    error_message = "The runtime needs isolated, private storage and an RBAC-enabled signing key vault."
  }
  assert {
    condition = (
      !strcontains(aws_iam_role_policy.plan["plan"].policy, "lambda:") &&
      !strcontains(aws_iam_role_policy.deploy.policy, "lambda:") &&
      !strcontains(aws_iam_role_policy.deploy.policy, "iam:PassRole") &&
      strcontains(aws_iam_role_policy.deploy.policy, "/apis/demoapi123/integrations")
    )
    error_message = "The OIDC roles must not invoke or manage Lambda."
  }
}

run "reject_oidc_wildcards" {
  command = plan
  variables {
    github_repository = "team/*"
  }
  expect_failures = [var.github_repository]
}
