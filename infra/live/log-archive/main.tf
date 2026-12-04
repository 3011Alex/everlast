# Log-Archiv-Konto: Ziel des Organisations-Trails. Nur geplant, nie angewendet. Zugriff per Rolle aus dem
# Management-Konto (OrganizationAccountAccessRole, beim Anlegen des Kontos erzeugt).
terraform {
  required_version = ">= 1.10"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.75"
    }
  }

  backend "s3" {
    bucket       = "everlast-tofu-state"
    key          = "log-archive/terraform.tfstate"
    region       = "eu-central-1"
    encrypt      = true
    kms_key_id   = "alias/everlast-tofu-state"
    use_lockfile = true
  }
}

provider "aws" {
  region = "eu-central-1"
  # Ohne Rolle (leer) nur für den Plan ohne Konto
  dynamic "assume_role" {
    for_each = var.konto_rolle_arn == "" ? [] : [var.konto_rolle_arn]
    content {
      role_arn = assume_role.value
    }
  }
  default_tags {
    tags = { projekt = "everlast", verwaltet = "opentofu", root = "log-archive" }
  }
}

module "log_archive" {
  source = "../../modules/aws-log-archive"

  bucket                = "everlast-org-trail"
  account_id            = var.account_id
  management_account_id = var.management_account_id
  organization_id       = var.organization_id
}

output "trail" {
  sensitive = true # nicht ins öffentliche CI-Log; lesen: tofu output -json
  value     = module.log_archive.trail
}
