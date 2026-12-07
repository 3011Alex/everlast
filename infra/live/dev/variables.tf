variable "konto_rolle_arn" {
  description = "Rolle im Workload-Konto (OrganizationAccountAccessRole o. ä.); leer = Plan ohne Konto."
  type        = string
  default     = ""
}

variable "konto_id" {
  description = "ID des Workload-Kontos (Ausgabe konto_ids von live/management)."
  type        = string
}

variable "worker_anzahl" {
  description = "0 beim ersten Apply (Parameter fehlen noch), danach 1."
  type        = number
  default     = 1
}

variable "hostname" {
  type = string
}

variable "zone_name" {
  type = string
}

variable "cloudflare_zone_id" {
  type = string
}

variable "vercel_team_id" {
  type    = string
  default = null
}

variable "supabase_organization_id" {
  type = string
}

variable "supabase_publishable_key" {
  type    = string
  default = null
}

variable "llm_base_url" {
  type = string
}

variable "chat_model" {
  type = string
}

variable "sentry_dsn" {
  type      = string
  default   = null
  sensitive = true
}

variable "worker_image" {
  description = "Signiertes Worker-Image per Digest aus release.yml (ref-worker.txt)."
  type        = string
}

variable "alarm_email" {
  type    = string
  default = null
}

variable "flow_logs" {
  description = "VPC-Flow-Logs anlegen. false nur für den Plan ohne Konto (beispiel.tfvars): Das Modul fragt die Konto-ID per API ab."
  type        = bool
  default     = true
}
