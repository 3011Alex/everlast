# Werte: echte in einer gitignorierten *.auto.tfvars, Beispielwerte (für den Plan ohne Konto) in beispiel.tfvars

variable "konten" {
  type = map(object({
    email = string
    ou    = string
  }))
}

variable "identity_center" {
  type = object({
    instance_arn      = string
    identity_store_id = string
  })
}

variable "trail" {
  description = "null im ersten Durchlauf; danach Ausgabe trail von live/log-archive."
  type = object({
    bucket      = string
    kms_key_arn = string
  })
  default = null
}

variable "budget" {
  type = object({
    limit_usd = number
    email     = string
  })
}
