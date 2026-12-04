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
  description = "Ollama-kompatible API für den Worker (Embeddings): lokaler Container, Fake (CI) oder extern."
  type        = string
}

variable "embed_model" {
  description = "Embedding-Modell; muss 1024 Dimensionen liefern. Wechsel = alle Quellen neu verarbeiten."
  type        = string
}

variable "chat_model" {
  description = "Sprachmodell des Workers für Präsentationen (ADR 0011). Der Chat der App nimmt das Modell der Farbe."
  type        = string
}

# ── Sprachmodell (Ollama) ─────────────────────────────────────────────────────────────────────────
variable "ollama_image" {
  description = "Ollama-Image, per Digest gepinnt (manuell aktualisiert wie Caddy, siehe Runbook release.md)."
  type        = string
  default     = "ollama/ollama:0.40.21@sha256:8079c3b9ed3c128e1eb2f5f59157f5ad895b7050eb8a9fcd4c06f496b282c3fd"
}

variable "ollama_memory_mb" {
  description = "Speichergrenze für Ollama: Embedding- und Chat-Modell geladen (bge-m3 + qwen3.5:2b ≈ 5 GB) plus Reserve."
  type        = number
  default     = 6144
}

variable "sentry_dsn" {
  description = "Sentry-DSN für den Worker (optional). Die Web-App bekommt sie über die Farb-Umgebung (release.sh)."
  type        = string
  default     = null
  sensitive   = true
}
