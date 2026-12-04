#!/usr/bin/env bash
# Prüft die lokalen Voraussetzungen und sagt bei jedem Fehler, was zu tun ist.
set -uo pipefail
cd "$(dirname "$0")/.."

fehler=0
ok()   { printf '  \033[32m✓\033[0m %s\n' "$1"; }
warn() { printf '  \033[33m!\033[0m %s\n' "$1"; }
fail() { printf '  \033[31m✗\033[0m %s\n' "$1"; fehler=1; }

echo "Werkzeuge"
for t in git docker mise make jq psql; do
  if command -v "$t" >/dev/null; then ok "$t"; else fail "$t fehlt"; fi
done
if command -v mise >/dev/null; then
  if ! fehlend=$(mise ls --current --missing 2>&1); then
    fail "mise meldet einen Fehler (ggf. 'mise trust'): $fehlend"
  elif [ -n "$fehlend" ]; then
    fail "mise-Werkzeuge fehlen – 'mise install' ausführen"
  else
    ok "mise-Werkzeuge vollständig"
  fi
fi

echo "Docker"
if docker info >/dev/null 2>&1; then
  ok "Docker-Daemon erreichbar ($(docker info --format '{{.ServerVersion}}'))"
else
  fail "Docker-Daemon nicht erreichbar (läuft er? ist der Nutzer in der Gruppe 'docker'?)"
fi

echo "Repository"
case "$PWD" in
  /mnt/[a-z]/*) warn "Repo liegt auf einem Windows-Laufwerk ($PWD) – Builds sind dort deutlich langsamer" ;;
  *) ok "Repo liegt im Linux-Dateisystem" ;;
esac
# grep ohne -q: liest die ganze Ausgabe, sonst kann git per SIGPIPE abbrechen und ein Fund geht verloren
if [ "$(git ls-files --eol | grep -c 'w/crlf')" -gt 0 ]; then
  fail "Dateien mit CRLF im Arbeitsverzeichnis – 'git add --renormalize .' ausführen"
else
  ok "Zeilenenden LF"
fi

if [ "$(uname -s)" = "Linux" ]; then
  echo "System"
  instanzen=$(sysctl -n fs.inotify.max_user_instances 2>/dev/null || echo 0)
  if [ "$instanzen" -ge 512 ]; then ok "inotify-Instanzen: $instanzen"; else warn "inotify-Instanzen nur $instanzen (empfohlen ≥ 512)"; fi
  # Supabase, zwei App-Farben, Worker und Sprachmodell (Ollama bis 6 GB) laufen gleichzeitig
  ram=$(awk '/MemTotal/ { print int($2 / 1024 / 1024) }' /proc/meminfo)
  if [ "$ram" -ge 12 ]; then ok "Arbeitsspeicher: $ram GB"; else warn "Arbeitsspeicher nur $ram GB (empfohlen ≥ 12 GB; WSL: memory in .wslconfig)"; fi
  # Ollama-Image ~9 GB, Modelle ~4 GB, Supabase-Images ~5 GB
  ziel=$(docker info -f '{{.DockerRootDir}}' 2>/dev/null || echo /)
  frei=$(df -BG --output=avail "$ziel" 2>/dev/null | tail -1 | tr -dc 0-9)
  if [ -z "$frei" ]; then warn "Freier Platz für Docker nicht ermittelbar ($ziel; z. B. Docker Desktop) – empfohlen ≥ 20 GB"
  elif [ "$frei" -ge 20 ]; then ok "Freier Platz für Docker: $frei GB"; else warn "Nur $frei GB frei für Docker (empfohlen ≥ 20 GB)"; fi
fi

if [ "$fehler" -ne 0 ]; then echo; echo "Nicht alle Voraussetzungen erfüllt."; exit 1; fi
echo; echo "Alles bereit."
