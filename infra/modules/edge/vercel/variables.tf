variable "umgebung" {
  type = string
}

variable "team_id" {
  type    = string
  default = null
}

variable "hostname" {
  type = string
}

variable "supabase_url" {
  type = string
}

variable "supabase_publishable_key" {
  description = "Nach dem ersten Apply des Supabase-Projekts setzen (Dashboard bzw. supabase projects api-keys)."
  type        = string
  default     = null
}

variable "llm_base_url" {
  description = "Ollama-kompatibler Inferenz-Endpunkt (ADR 0005)."
  type        = string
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

variable "chat_limit_pro_minute" {
  type    = number
  default = 20
}
