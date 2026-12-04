variable "state_passphrase" {
  description = "Passphrase für die State-Verschlüsselung (mind. 16 Zeichen); setzt scripts/tofu.sh."
  type        = string
  sensitive   = true
}

# Die folgenden Werte schreibt scripts/release.sh in release.auto.tfvars.json (gitignored), damit ein späteres
# `make up` den Release-Stand nicht zurückdreht.
variable "colors" {
  # worker_image: mit welchem Worker die Farbe released wurde – nur für rollback.sh, der Stack nutzt worker_image
  type = map(object({
    image        = string
    env          = map(string)
    worker_image = optional(string)
  }))
  default = {}
}

variable "active_color" {
  type    = string
  default = null
}

variable "preview_color" {
  type    = string
  default = null
}

variable "worker_image" {
  type    = string
  default = null
}

variable "worker_count" {
  type    = number
  default = 1
}

variable "worker_db_password" {
  description = "Setzt scripts/tofu.sh aus .runtime/worker-db-passwort."
  type        = string
  sensitive   = true
}

# LLM: Standardwerte stehen in llm-standard.json (liest auch scripts/release-lib.sh für die Web-App). Abweichend
# (Fake in CI, eigener Server) in einer gitignorierten llm.auto.tfvars.json setzen – Adressen aus dem Heimnetz
# gehören nie ins Repo.
variable "llm_base_url" {
  type    = string
  default = null
}

variable "embed_model" {
  type    = string
  default = null
}

# tflint-ignore: terraform_unused_declarations # absichtlich ungenutzt (siehe description)
variable "chat_model" {
  description = "Nur für die Web-App (über release.sh in der Farb-Umgebung); hier deklariert, damit die tfvars gültig bleiben."
  type        = string
  default     = null
}

# Fehlerberichte (optional): in einer gitignorierten sentry.auto.tfvars.json setzen. Der Worker bekommt sie hier,
# die Web-App über die Farb-Umgebung (release.sh) – ein Wechsel geht dort durch Gate 2.
variable "sentry_dsn" {
  type      = string
  default   = null
  sensitive = true
}
