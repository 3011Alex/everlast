variable "umgebung" {
  type = string
}

variable "organization_id" {
  description = "Slug der Supabase-Organisation."
  type        = string
}

variable "hostname" {
  description = "Öffentlicher Name der App (Redirect-Ziel der Anmeldung)."
  type        = string
}

variable "instance_size" {
  description = "Compute-Größe; null = Standard des Plans."
  type        = string
  default     = null
}
