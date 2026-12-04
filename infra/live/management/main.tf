# Organisation (Management-Konto): Konten, Guardrails, Identity Center, Trail, Budget. Nur geplant, nie angewendet.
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
    key          = "management/terraform.tfstate"
    region       = "eu-central-1"
    encrypt      = true
    kms_key_id   = "alias/everlast-tofu-state"
    use_lockfile = true
  }
}

provider "aws" {
  region = "eu-central-1"
  default_tags {
    tags = { projekt = "everlast", verwaltet = "opentofu", root = "management" }
  }
}

module "org" {
  source = "../../modules/aws-org"

  konten          = var.konten
  identity_center = var.identity_center
  trail           = var.trail
  budget          = var.budget
}

output "konto_ids" {
  sensitive = true # nicht ins öffentliche CI-Log; lesen: tofu output -json
  value     = module.org.konto_ids
}

output "organization_id" {
  sensitive = true # nicht ins öffentliche CI-Log; lesen: tofu output -json
  value     = module.org.organization_id
}
