# Bootstrap (Management-Konto): State-Bucket und OIDC-Rollen. Nur geplant, nie angewendet – erster Apply von Hand
# mit lokalem State und einem Identity-Center-Admin, danach Umzug in den eigenen Bucket (docs/runbooks/erster-apply.md).
terraform {
  required_version = ">= 1.10"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.75"
    }
  }

  # Zustand der Cloud-Roots: S3 mit KMS (serverseitig) und nativem Locking (Lockfile im Bucket, kein DynamoDB)
  backend "s3" {
    bucket       = "everlast-tofu-state"
    key          = "bootstrap/terraform.tfstate"
    region       = "eu-central-1"
    encrypt      = true
    kms_key_id   = "alias/everlast-tofu-state"
    use_lockfile = true
  }
}

provider "aws" {
  region = "eu-central-1"
  default_tags {
    tags = { projekt = "everlast", verwaltet = "opentofu", root = "bootstrap" }
  }
}

module "bootstrap" {
  source = "../../modules/aws-bootstrap"

  state_bucket = "everlast-tofu-state"
  github_repo  = "3011Alex/everlast"
}

output "rollen" {
  sensitive = true # nicht ins öffentliche CI-Log; lesen: tofu output -json
  value     = { plan = module.bootstrap.plan_role_arn, apply = module.bootstrap.apply_role_arn }
}
