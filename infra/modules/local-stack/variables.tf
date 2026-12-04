variable "colors" {
  description = "Laufende Farben der Web-App: Image und Umgebung je Farbe. Fehlt eine Farbe, läuft sie nicht."
  type = map(object({
    image = string
    env   = map(string)
  }))
  default = {}

  validation {
    condition     = alltrue([for c in keys(var.colors) : contains(["blue", "green"], c)])
    error_message = "Erlaubte Farben: blue, green."
  }
}

variable "active_color" {
  description = "Farbe hinter notebook.localhost (null = noch keine; dann antwortet Caddy mit 502)."
  type        = string
  default     = null
}

variable "preview_color" {
  description = "Farbe hinter preview.notebook.localhost: während eines Releases die neue, danach die alte (Rollback-Ziel); null → 502."
  type        = string
  default     = null
}

variable "http_port" {
  description = "Port auf 127.0.0.1, unter dem Caddy erreichbar ist (scripts/release-lib.sh nutzt denselben)."
  type        = number
  default     = 8080
}

variable "supabase_network" {
  description = "Docker-Netz der lokalen Supabase (supabase start legt es an)."
  type        = string
  default     = "supabase_network_everlast"
}

variable "caddy_image" {
  description = "Caddy-Image, per Digest gepinnt."
  type        = string
  default     = "caddy:2.11.9-alpine@sha256:003a97808e781aa9f7e75cc2f43d34d461099031faf5e20faefb9f61126836f0"
}

variable "runtime_dir" {
  description = "Verzeichnis für generierte Laufzeitdateien (Caddyfile); gitignored."
  type        = string
}

# ── Ingest-Worker ─────────────────────────────────────────────────────────────────────────────────
variable "worker_image" {
  description = "Image des Ingest-Workers (null = kein Worker). Nicht blue/green: muss mit beiden App-Versionen laufen."
  type        = string
  default     = null
}

variable "worker_count" {
  description = "Anzahl Worker-Container; pgmq verteilt die Nachrichten (horizontal skalierbar)."
  type        = number
  default     = 1

  validation {
    condition     = var.worker_count >= 0 && var.worker_count <= 16
    error_message = "worker_count: 0 bis 16."
  }
}

variable "worker_db_password" {
  description = "Login-Passwort der Rolle ingest_worker (setzt scripts/worker-passwort.sh in der Datenbank)."
  type        = string
  sensitive   = true
}

variable "llm_base_url" {
  description = "Ollama-kompatible API für Embeddings (und später Chat): lokaler Container, Fake (CI) oder extern."
  type        = string
}

variable "embed_model" {
  description = "Embedding-Modell; muss 1024 Dimensionen liefern. Wechsel = alle Quellen neu verarbeiten."
  type        = string
  default     = "bge-m3"
}
