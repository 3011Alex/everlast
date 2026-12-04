variable "umgebung" {
  type = string
}

variable "zone_id" {
  type = string
}

variable "zone_name" {
  description = "Domain der Zone, z. B. example.com."
  type        = string
}

variable "hostname" {
  description = "Vollständiger Name der App, z. B. notebook.example.com."
  type        = string

  validation {
    condition     = endswith(var.hostname, ".${var.zone_name}")
    error_message = "hostname muss in der Zone liegen."
  }
}

variable "vercel_ziel" {
  type    = string
  default = "cname.vercel-dns.com"
}

variable "caa" {
  description = "CAA-Einträge an der Zonen-Spitze setzen (nur, wenn die Domain allein diesem Projekt gehört)."
  type        = bool
  default     = true
}
