variable "name" {
  type    = string
  default = "everlast"
}

variable "umgebung" {
  type = string
}

variable "konto_id" {
  description = "ID des Workload-Kontos der Umgebung (Ausgabe konto_ids von live/management)."
  type        = string
}

variable "flow_logs" {
  description = "VPC-Flow-Logs anlegen. false nur für den Plan ohne Konto: Das Modul fragt die Konto-ID per API ab."
  type        = bool
}

variable "region" {
  type    = string
  default = "eu-central-1"
}

variable "vpc_cidr" {
  type = string
}

variable "hostname" {
  description = "Öffentlicher Name der App, z. B. notebook.example.com."
  type        = string
}

variable "zone_name" {
  type = string
}

variable "cloudflare_zone_id" {
  type = string
}

variable "caa" {
  type    = bool
  default = true
}

variable "vercel_team_id" {
  type    = string
  default = null
}

variable "supabase_organization_id" {
  type = string
}

variable "supabase_instance_size" {
  type    = string
  default = null
}

variable "supabase_publishable_key" {
  description = "Erst nach dem ersten Apply bekannt (Runbook erster-apply)."
  type        = string
  default     = null
}

variable "llm_base_url" {
  type = string
}

variable "chat_model" {
  type = string
}

variable "embed_model" {
  type    = string
  default = "bge-m3"
}

variable "sentry_dsn" {
  type      = string
  default   = null
  sensitive = true
}

variable "worker_image" {
  type = string
}

variable "worker_anzahl" {
  type    = number
  default = 1
}

variable "worker_instance_type" {
  type    = string
  default = "t3.small"
}

variable "alarm_email" {
  type    = string
  default = null
}
