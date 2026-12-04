variable "konten" {
  description = "Member-Konten: Name → E-Mail der Root-Adresse und OU (Security oder Workloads)."
  type = map(object({
    email = string
    ou    = string
  }))

  validation {
    condition     = alltrue([for k in values(var.konten) : contains(["Security", "Workloads"], k.ou)])
    error_message = "OU muss Security oder Workloads sein."
  }
}

variable "regionen" {
  description = "Erlaubte Regionen (Datenhaltung in der EU)."
  type        = list(string)
  default     = ["eu-central-1", "eu-west-1"]

  validation {
    condition     = length(var.regionen) > 0 && alltrue([for r in var.regionen : can(regex("^eu-[a-z]+-[0-9]$", r))])
    error_message = "Nur EU-Regionen."
  }
}

variable "identity_center" {
  description = "Identity-Center-Instanz (wird einmalig in der Konsole aktiviert, siehe Runbook erster-apply.md)."
  type = object({
    instance_arn      = string
    identity_store_id = string
  })
}

variable "trail_name" {
  type    = string
  default = "organisation"
}

variable "trail" {
  description = "Bucket und KMS-Schlüssel aus live/log-archive; null = noch kein Trail (erster Durchlauf)."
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
