terraform {
  required_version = ">= 1.11.0"
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
    azurerm = {
      source  = "hashicorp/azurerm"
      version = "~> 4.0"
    }
    azapi = {
      source  = "Azure/azapi"
      version = "~> 2.5"
    }
    # The partial S3 state can still contain data.archive_file.backend. Keep
    # its locked provider for the first refresh, without building a Lambda ZIP.
    archive = {
      source  = "hashicorp/archive"
      version = "~> 2.7"
    }
  }
  backend "s3" {
    key          = "app/terraform.tfstate"
    encrypt      = true
    use_lockfile = true
  }
}

provider "aws" {
  region = var.cloud.aws_region
}

provider "azapi" {
  skip_provider_registration = true
}

provider "azurerm" {
  features {}
  resource_provider_registrations = "none"
  storage_use_azuread             = true
}

# Public identifiers only. The bootstrap output supplies this object to CI.
variable "cloud" {
  type = object({
    project            = string
    aws_region         = string
    storage_account_id = string
    website_url        = string
    table_endpoint     = string
    tenant_id          = string
    api_client_id      = string
    functions = object({
      group_id       = string
      group_name     = string
      location       = string
      identity_id    = string
      client_id      = string
      storage_name   = string
      deployment_url = string
      vault_uri      = string
    })
  })
}

data "aws_caller_identity" "current" {}

locals {
  project    = var.cloud.project
  account_id = data.aws_caller_identity.current.account_id
  origin     = trimsuffix(var.cloud.website_url, "/")
}

resource "azurerm_storage_account_static_website" "frontend" {
  storage_account_id = var.cloud.storage_account_id
  index_document     = "index.html"
}

# Forget the AzureRM binding without refreshing its key-based table client.
removed {
  from = azurerm_storage_table.documents
  lifecycle {
    destroy = false
  }
}

locals {
  table_service_id = "${trimsuffix(var.cloud.storage_account_id, "/")}/tableServices/default"
  table_name       = "Documents"
  table_api        = "2023-05-01"
}

import {
  to = azapi_resource.documents
  id = "${local.table_service_id}/tables/${local.table_name}?api-version=${local.table_api}"
}

resource "azapi_resource" "documents" {
  type      = "Microsoft.Storage/storageAccounts/tableServices/tables@${local.table_api}"
  parent_id = local.table_service_id
  name      = local.table_name
  body      = { properties = {} }

  lifecycle {
    prevent_destroy = true
  }
}

output "table_name" {
  value = azapi_resource.documents.name
}
