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

resource "azurerm_storage_table" "documents" {
  name               = "Documents"
  storage_account_id = var.cloud.storage_account_id
}

resource "aws_s3_bucket" "uploads" {
  bucket        = "${local.project}-uploads-${local.account_id}"
  force_destroy = true # Only demo uploads. Never use this bucket for state.
}

resource "aws_s3_bucket_public_access_block" "uploads" {
  bucket                  = aws_s3_bucket.uploads.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

# The deployment job writes the SAS directly to the vault, outside Terraform state.
resource "aws_secretsmanager_secret" "table" {
  name_prefix             = "${local.project}-table-"
  recovery_window_in_days = 0
}

output "table_secret_arn" {
  value = aws_secretsmanager_secret.table.arn
}

output "table_name" {
  value = azurerm_storage_table.documents.name
}
