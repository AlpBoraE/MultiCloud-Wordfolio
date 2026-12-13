terraform {
  required_version = ">= 1.11, < 2.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
    azurerm = {
      source  = "hashicorp/azurerm"
      version = "~> 4.0"
    }
    azuread = {
      source  = "hashicorp/azuread"
      version = "~> 3.0"
    }
    random = {
      source  = "hashicorp/random"
      version = "~> 3.7"
    }
  }
}

variable "project" {
  description = "Unique lowercase prefix used by both Terraform roots."
  type        = string
  validation {
    condition     = can(regex("^[a-z0-9]{3,16}$", var.project))
    error_message = "Use 3 to 16 lowercase letters or digits for project."
  }
}

variable "github_repository" {
  description = "Repository segment of the GitHub OIDC subject: owner@owner_id/repo@repo_id, or owner/repo for legacy subjects."
  type        = string
  validation {
    condition     = can(regex("^[a-zA-Z0-9-]+(@[0-9]+/[a-zA-Z0-9_.-]+@[0-9]+|/[a-zA-Z0-9_.-]+)$", var.github_repository))
    error_message = "Use owner@owner_id/repo@repo_id or owner/repo, matching GitHub's exact case."
  }
}

variable "aws_region" {
  type    = string
  default = "eu-central-1"
}

variable "azure_location" {
  type    = string
  default = "westeurope"
}

variable "existing_oidc_provider_arn" {
  description = "Existing AWS GitHub OIDC provider ARN if one is already configured for sts.amazonaws.com."
  type        = string
  default     = null
}

provider "aws" {
  region = var.aws_region
}

provider "azurerm" {
  features {}
  resource_provider_registrations = "none"
  resource_providers_to_register  = ["Microsoft.ManagedIdentity", "Microsoft.Storage", "Microsoft.Web", "Microsoft.KeyVault"]
  storage_use_azuread             = true
}

data "aws_caller_identity" "current" {}
data "azurerm_client_config" "current" {}

locals {
  github_issuer = "https://token.actions.githubusercontent.com"
  subjects = {
    plan   = "repo:${var.github_repository}:pull_request"
    deploy = "repo:${var.github_repository}:ref:refs/heads/main"
  }
}
