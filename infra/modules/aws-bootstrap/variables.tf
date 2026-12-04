variable "name" {
  description = "Präfix für Namen (Rollen, KMS-Alias)."
  type        = string
  default     = "everlast"
}

variable "state_bucket" {
  description = "Name des State-Buckets (global eindeutig)."
  type        = string
}

variable "github_repo" {
  description = "GitHub-Repository im Format owner/name, dem die OIDC-Rollen vertrauen."
  type        = string

  validation {
    condition     = can(regex("^[A-Za-z0-9-]+/[A-Za-z0-9._-]+$", var.github_repo))
    error_message = "Format owner/name, ohne Wildcards."
  }
}
