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

module "stack" {
  source = "../../modules/local-stack"

  colors        = var.colors
  active_color  = var.active_color
  preview_color = var.preview_color
  runtime_dir   = "${path.root}/.runtime"
}
