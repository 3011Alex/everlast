variable "name" {
  type    = string
  default = "everlast"
}

variable "umgebung" {
  description = "dev oder prod."
  type        = string

  validation {
    condition     = contains(["dev", "prod"], var.umgebung)
    error_message = "dev oder prod."
  }
}

variable "konto_id" {
  description = "ID des Workload-Kontos – für Key-Policy und Parameter-ARNs (ohne API-Aufruf, Plan ohne Konto)."
  type        = string

  validation {
    condition     = can(regex("^[0-9]{12}$", var.konto_id))
    error_message = "Zwölfstellige Konto-ID."
  }
}

variable "region" {
  type    = string
  default = "eu-central-1"
}

variable "vpc_id" {
  type = string
}

variable "subnet_ids" {
  description = "Private Subnetze (mit NAT) – die Instanzen haben keine öffentliche IP."
  type        = list(string)
}

variable "worker_image" {
  description = "Signiertes Worker-Image per Digest, z. B. ghcr.io/3011alex/everlast-worker@sha256:… (release.yml)."
  type        = string

  validation {
    condition     = can(regex("^[a-z0-9./-]+@sha256:[0-9a-f]{64}$", var.worker_image))
    error_message = "Nur per Digest (…@sha256:…) – ein Tag ließe sich nachträglich umbiegen."
  }
}

variable "anzahl" {
  description = "Feste Zahl der Worker (min = max = gewünscht). 0 beim ersten Apply, bevor die Parameter gesetzt sind."
  type        = number
  default     = 1

  validation {
    condition     = var.anzahl >= 0 && var.anzahl <= 20
    error_message = "0 bis 20."
  }
}

variable "instance_type" {
  type    = string
  default = "t3.small"
}

variable "alarm_email" {
  type    = string
  default = null
}
