# Lokaler Stack: Web-App in zwei Farben (Blue/Green) hinter Caddy. Supabase läuft separat (supabase start);
# die App hängt zusätzlich in dessen Docker-Netz und erreicht die API intern über Kong.

data "docker_network" "supabase" {
  name = var.supabase_network
}

resource "docker_network" "stack" {
  name = "everlast"
}

# Eigenes Netz für das Sprachmodell: Die Ollama-API hat keine Anmeldung (Modelle laden, löschen) – erreichbar nur
# für Web-App und Worker, nicht für die übrigen Container im Supabase-Netz
resource "docker_network" "llm" {
  name = "everlast-llm"
}

# ── Web-App je Farbe ──────────────────────────────────────────────────────────────────────────────
# Image als Tag (kein docker_image-Resource): Images baut bzw. holt release.sh; beide Farben dürfen dasselbe
# Image nutzen, ohne dass ein destroy es der anderen wegnimmt. Healthcheck und Nutzer kommen aus dem Image.
resource "docker_container" "web" {
  for_each = var.colors

  name  = "everlast-web-${each.key}"
  image = each.value.image
  # Embedding wie beim Worker für beide Farben gleich (Fragen und Abschnitte müssen dasselbe Modell nutzen);
  # das Chat-Modell kommt dagegen aus der Farb-Umgebung (blue/green, siehe ADR 0006)
  env = [for k, v in merge(each.value.env, {
    APP_COLOR      = each.key
    EMBED_BASE_URL = var.llm_base_url
    EMBED_MODEL    = var.embed_model
  }) : "${k}=${v}"]
  restart = "unless-stopped"

  # apply wartet, bis der Healthcheck grün ist – sonst Fehler (Gate 1 im Release)
  wait         = true
  wait_timeout = 90

  networks_advanced {
    name    = docker_network.stack.id
    aliases = ["everlast-web-${each.key}"]
  }
  networks_advanced {
    name = data.docker_network.supabase.id
  }
  networks_advanced {
    name = docker_network.llm.id
  }

  # Härtung: nur lesbares Dateisystem, keine Capabilities, keine Rechteausweitung, Grenzen, rotierende Logs
  read_only     = true
  security_opts = ["no-new-privileges:true"]
  capabilities {
    drop = ["ALL"]
  }
  tmpfs = {
    "/tmp"                      = "rw,noexec,nosuid,size=64m"
    "/app/apps/web/.next/cache" = "rw,noexec,nosuid,size=64m"
  }
  memory      = 512
  memory_swap = 512 # = memory: kein Swap (sonst meldet Docker 2× memory zurück → Dauer-Diff)
  log_driver  = "json-file"
  log_opts = {
    max-size = "10m"
    max-file = "3"
  }
}

# ── Caddy ─────────────────────────────────────────────────────────────────────────────────────────
resource "local_file" "caddyfile" {
  filename             = "${var.runtime_dir}/caddy/Caddyfile"
  file_permission      = "0644"
  directory_permission = "0755"
  content              = file("${path.module}/Caddyfile.tftpl")
}

# Umschalten = Routen-Datei ersetzen, kein Caddy-Reload (Caddy liest sie je Request, siehe Caddyfile.tftpl).
# Atomar per rename im gemounteten Verzeichnis – local_file schriebe per Löschen/Truncate, ein Request genau
# dazwischen bekäme 502. Inhalt bewusst nicht in den Triggern (zur Plan-Zeit gelesen → Plan nie leer); eine von
# Hand geänderte Datei erkennt stattdessen die Vorprüfung der Release-Skripte (release-lib.sh).
resource "terraform_data" "route" {
  for_each = { aktiv = var.active_color, preview = var.preview_color }

  triggers_replace = [each.value] # Dateien liegen auf dem Host, überleben also auch einen neuen Caddy-Container

  provisioner "local-exec" {
    environment = {
      DATEI = "${abspath(dirname(local_file.caddyfile.filename))}/${each.key}"
      FARBE = each.value == null ? "" : each.value
    }
    command = "umask 022 && printf %s \"$FARBE\" >\"$DATEI.tmp\" && chmod 644 \"$DATEI.tmp\" && mv -f \"$DATEI.tmp\" \"$DATEI\""
  }

  depends_on = [docker_container.web]

  lifecycle {
    precondition {
      condition     = each.value == null || contains(keys(var.colors), coalesce(each.value, "-"))
      error_message = "active_color und preview_color müssen auf laufende Farben zeigen (oder null sein)."
    }
  }
}

# Der Container hängt nicht von Releases ab und wird beim Umschalten nie ersetzt oder neu geladen.
resource "docker_container" "caddy" {
  name    = "everlast-caddy"
  image   = var.caddy_image
  restart = "unless-stopped"
  user    = "65534:65534" # nobody; Docker erlaubt Containern Ports < 1024 ohne Capability

  ports {
    internal = 80
    external = var.http_port
    ip       = "127.0.0.1"
  }
  volumes {
    host_path      = abspath(dirname(local_file.caddyfile.filename))
    container_path = "/etc/caddy"
    read_only      = true
  }
  networks_advanced {
    name = docker_network.stack.id
  }

  read_only     = true
  security_opts = ["no-new-privileges:true"]
  capabilities {
    drop = ["ALL"]
  }
  tmpfs = {
    "/data"   = "rw,noexec,nosuid,size=16m"
    "/config" = "rw,noexec,nosuid,size=16m"
  }
  memory      = 128
  memory_swap = 128
  log_driver  = "json-file"
  log_opts = {
    max-size = "10m"
    max-file = "3"
  }
}

# Neue Konfiguration ohne Neustart übernehmen (Admin-API nur im Container erreichbar)
resource "terraform_data" "caddy_reload" {
  triggers_replace = [sha256(local_file.caddyfile.content), docker_container.caddy.id]
  depends_on       = [terraform_data.route] # erst die Routen, dann die Konfiguration, die sie liest

  provisioner "local-exec" {
    command = <<-EOT
      for i in $(seq 1 15); do
        docker exec everlast-caddy caddy reload --config /etc/caddy/Caddyfile && exit 0
        sleep 1
      done
      exit 1
    EOT
  }
}

# ── Ingest-Worker ─────────────────────────────────────────────────────────────────────────────────
# Kein Port. Spricht nur mit Postgres (Rolle ingest_worker), Storage (signierte URLs über Kong) und dem LLM.
locals {
  # DSN null oder leer: ohne Sentry (coalesce überspringt beides)
  worker_sentry = coalesce(var.sentry_dsn, "-") == "-" ? [] : ["SENTRY_DSN=${var.sentry_dsn}"]
}

resource "docker_container" "worker" {
  count = var.worker_image == null ? 0 : var.worker_count

  name    = "everlast-worker-${count.index + 1}"
  image   = var.worker_image
  restart = "unless-stopped"
  env = concat([
    "PGHOST=db",
    "PGPORT=5432",
    "PGDATABASE=postgres",
    "PGUSER=ingest_worker",
    "PGPASSWORD=${var.worker_db_password}",
    "LLM_BASE_URL=${var.llm_base_url}",
    "EMBED_MODEL=${var.embed_model}",
    "CHAT_MODEL=${var.chat_model}",
    "STORAGE_ORIGIN=http://kong:8000",
  ], local.worker_sentry)
  # Bei SIGTERM gibt der Worker seine Nachricht sofort frei (set_vt 0) und beendet sich
  stop_timeout = 10

  wait         = true
  wait_timeout = 60

  networks_advanced {
    name = data.docker_network.supabase.id
  }
  networks_advanced {
    name = docker_network.llm.id
  }

  read_only     = true
  security_opts = ["no-new-privileges:true"]
  capabilities {
    drop = ["ALL"]
  }
  tmpfs = {
    "/tmp" = "rw,noexec,nosuid,size=16m"
  }
  memory      = 768 # Worker + Parser-Kindprozess (max. 384 MB Heap)
  memory_swap = 768
  log_driver  = "json-file"
  log_opts = {
    max-size = "10m"
    max-file = "3"
  }
}

# ── Sprachmodell (Ollama) ─────────────────────────────────────────────────────────────────────────
# Läuft immer mit, auch wenn die App ein anderes LLM nutzt (CI: Fake) – so belegt jeder e2e-Lauf, dass der
# gehärtete Container startet und gesund wird. Modelle lädt scripts/llm-bereit.sh nur bei Bedarf.
# Läuft als root (das Image ist so gebaut, das Modell-Volume gehört root), aber ohne jede Capability, mit
# schreibgeschütztem Dateisystem und ohne Port nach außen.
resource "docker_container" "ollama" {
  name    = "everlast-ollama"
  image   = var.ollama_image
  restart = "unless-stopped"
  env = [
    "OLLAMA_NUM_PARALLEL=1",      # CPU: Anfragen nacheinander, dafür jede schnell
    "OLLAMA_MAX_LOADED_MODELS=2", # Embedding + Chat gleichzeitig im Speicher
    "OLLAMA_KEEP_ALIVE=30m",
  ]

  healthcheck {
    test         = ["CMD", "ollama", "list"]
    interval     = "10s"
    timeout      = "5s"
    retries      = 5
    start_period = "10s"
  }
  wait         = true
  wait_timeout = 120

  networks_advanced {
    name    = docker_network.llm.id
    aliases = ["everlast-ollama"]
  }
  # Benanntes Volume, bewusst NICHT von OpenTofu verwaltet: übersteht destroy (make down, e2e) – die Modelle
  # (einige GB) müssen nicht jedes Mal neu geladen werden
  volumes {
    volume_name    = "everlast-ollama"
    container_path = "/root/.ollama"
  }

  read_only     = true
  security_opts = ["no-new-privileges:true"]
  capabilities {
    drop = ["ALL"]
  }
  tmpfs = {
    "/tmp" = "rw,noexec,nosuid,size=64m"
  }
  memory      = var.ollama_memory_mb
  memory_swap = var.ollama_memory_mb
  cpu_shares  = 256 # niedrige Priorität: Healthchecks und Datenbank bleiben auch während einer Antwort flüssig
  log_driver  = "json-file"
  log_opts = {
    max-size = "10m"
    max-file = "3"
  }
}
