variable "bucket" {
  description = "Name des Trail-Buckets (global eindeutig)."
  type        = string
}

variable "account_id" {
  description = "ID des Log-Archiv-Kontos (Ausgabe konto_ids von live/management)."
  type        = string

  validation {
    condition     = can(regex("^[0-9]{12}$", var.account_id))
    error_message = "12-stellige Konto-ID."
  }
}

variable "management_account_id" {
  type = string

  validation {
    condition     = can(regex("^[0-9]{12}$", var.management_account_id))
    error_message = "12-stellige Konto-ID."
  }
}

variable "organization_id" {
  type = string
}

variable "region" {
  description = "Region des Trails (Heimatregion im Management-Konto)."
  type        = string
  default     = "eu-central-1"
}

variable "trail_name" {
  type    = string
  default = "organisation"
}

variable "aufbewahrung_tage" {
  type    = number
  default = 400
}
