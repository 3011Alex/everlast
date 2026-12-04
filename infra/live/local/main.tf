# Lokale Umgebung – wird wirklich angewendet. Einstieg immer über scripts/tofu.sh (setzt die State-Passphrase).
terraform {
  required_version = ">= 1.10"

  required_providers {
    docker = {
      source  = "kreuzwerker/docker"
      version = "~> 4.7"
    }
    local = {
      source  = "hashicorp/local"
      version = "~> 2.5"
    }
  }

  # State und Pläne verschlüsselt (enthalten Umgebungswerte der Container). Passphrase lokal zufällig erzeugt
  # (.runtime/, gitignored), in CI je Lauf neu.
  encryption {
    key_provider "pbkdf2" "lokal" {
      passphrase = var.state_passphrase
    }
    method "aes_gcm" "lokal" {
      keys = key_provider.pbkdf2.lokal
    }
    state {
      method   = method.aes_gcm.lokal
      enforced = true
    }
    plan {
      method   = method.aes_gcm.lokal
      enforced = true
    }
  }
}

provider "docker" {
  host = "unix:///var/run/docker.sock"
}

locals {
  llm_standard = jsondecode(file("${path.module}/llm-standard.json"))
}

module "stack" {
  source = "../../modules/local-stack"

  colors        = { for farbe, c in var.colors : farbe => { image = c.image, env = c.env } }
  active_color  = var.active_color
  preview_color = var.preview_color
  runtime_dir   = "${path.root}/.runtime"

  worker_image       = var.worker_image
  worker_count       = var.worker_count
  worker_db_password = var.worker_db_password
  llm_base_url       = coalesce(var.llm_base_url, local.llm_standard.llm_base_url)
  embed_model        = coalesce(var.embed_model, local.llm_standard.embed_model)
  chat_model         = coalesce(var.chat_model, local.llm_standard.chat_model)
  sentry_dsn         = var.sentry_dsn
}
