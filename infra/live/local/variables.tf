variable "state_passphrase" {
  description = "Passphrase für die State-Verschlüsselung (mind. 16 Zeichen); setzt scripts/tofu.sh."
  type        = string
  sensitive   = true
}

# Die folgenden Werte schreibt scripts/release.sh in release.auto.tfvars.json (gitignored), damit ein späteres
# `make up` den Release-Stand nicht zurückdreht.
variable "colors" {
  type = map(object({
    image = string
    env   = map(string)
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
