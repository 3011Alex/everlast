#!/usr/bin/env bash
# Gibt die Verbindungsdaten der lokalen Supabase als export-Zeilen aus: eval "$(scripts/supabase-env.sh)"
# Es sind die festen Demo-Werte der lokalen Entwicklungsumgebung, keine echten Geheimnisse.
set -euo pipefail
cd "$(dirname "$0")/.."
fehler=$(mktemp); trap 'rm -f "$fehler"' EXIT
status=$(pnpm exec supabase status -o json 2>"$fehler") || {
  echo "Lokale Supabase nicht erreichbar ('make db-up'?):" >&2; cat "$fehler" >&2; exit 1; }
echo "$status" | jq -r '
  "export SUPABASE_URL=\(.API_URL | @sh)",
  "export SUPABASE_PUBLISHABLE_KEY=\(.PUBLISHABLE_KEY | @sh)",
  "export SUPABASE_SECRET_KEY=\(.SECRET_KEY | @sh)",
  "export SUPABASE_DB_URL=\(.DB_URL | @sh)"'
