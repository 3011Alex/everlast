# Umgebung dev: nur geplant, nie angewendet (ADR 0008). Alle Werte in dev.auto.tfvars (gitignored) bzw. für den
# Plan ohne Konto in beispiel.tfvars. Zugangsdaten nie in Dateien: AWS per aws sso login (Runbook erster-apply), die
# übrigen Provider lesen CLOUDFLARE_API_TOKEN, VERCEL_API_TOKEN und SUPABASE_ACCESS_TOKEN aus der Umgebung.
terraform {
  required_version = ">= 1.10"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.75"
    }
    cloudflare = {
      source  = "cloudflare/cloudflare"
      version = "~> 5.29"
    }
    vercel = {
      source  = "vercel/vercel"
      version = "~> 5.27"
    }
    supabase = {
      source  = "supabase/supabase"
      version = "~> 1.11"
    }
    random = {
      source  = "hashicorp/random"
      version = "~> 3.7"
    }
  }

  backend "s3" {
    bucket       = "everlast-tofu-state"
    key          = "dev/terraform.tfstate"
    region       = "eu-central-1"
    encrypt      = true
    kms_key_id   = "alias/everlast-tofu-state"
    use_lockfile = true
  }
}

provider "aws" {
  region = "eu-central-1"
  # In das Workload-Konto der Umgebung (aws-org); leer nur für den Plan ohne Konto
  dynamic "assume_role" {
    for_each = var.konto_rolle_arn == "" ? [] : [var.konto_rolle_arn]
    content {
      role_arn = assume_role.value
    }
  }
  default_tags {
    tags = { projekt = "everlast", verwaltet = "opentofu", root = "dev" }
  }
}

provider "cloudflare" {}

provider "vercel" {}

provider "supabase" {}

module "umgebung" {
  source = "../../modules/umgebung"

  umgebung                 = "dev"
  konto_id                 = var.konto_id
  flow_logs                = var.flow_logs
  vpc_cidr                 = "10.10.0.0/16"
  hostname                 = var.hostname
  zone_name                = var.zone_name
  caa                      = false # CAA gilt für die ganze Zone und gehört genau einem State: prod
  cloudflare_zone_id       = var.cloudflare_zone_id
  vercel_team_id           = var.vercel_team_id
  supabase_organization_id = var.supabase_organization_id
  supabase_publishable_key = var.supabase_publishable_key
  llm_base_url             = var.llm_base_url
  chat_model               = var.chat_model
  sentry_dsn               = var.sentry_dsn
  worker_image             = var.worker_image
  worker_anzahl            = var.worker_anzahl
  alarm_email              = var.alarm_email
}

output "supabase_project_ref" {
  value = module.umgebung.supabase_project_ref
}

output "worker_parameter" {
  value = module.umgebung.worker_parameter
}

output "worker_ssm_pfad" {
  value = module.umgebung.worker_ssm_pfad
}
