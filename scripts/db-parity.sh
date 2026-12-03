#!/usr/bin/env bash
# Migrations-Parität: Das Schema einer Datenbank muss exakt dem entsprechen, was die Migrationen im Repo erzeugen.
# Jede Änderung „am Repo vorbei" (Dashboard, psql) fällt als Diff auf – Tabellen, Spalten, Policies, Grants,
# Funktionen in den Schemas public, storage und pgmq. Was der Diff nicht sieht (Rechte auf Objekte der
# pgmq-Extension, Rollen-Eigenschaften, Bucket-Einstellungen), prüft zusätzlich scripts/db-sicherheit.sql.
#
#   scripts/db-parity.sh                       prüft die lokale Datenbank
#   scripts/db-parity.sh --ziel <postgres-url> prüft eine andere Datenbank (z. B. Staging, per CI-Secret)
#   scripts/db-parity.sh --selbsttest          beweist, dass die Prüfung manuelle Änderungen wirklich erkennt
set -euo pipefail
cd "$(dirname "$0")/.."

SCHEMAS=public,storage,pgmq

# Gibt den Diff (ohne Kommentare/Leerzeilen) aus; bricht ab, wenn der Diff selbst fehlschlägt.
diff_ermitteln() {
  local ziel="$1" datei log
  datei=$(mktemp); log=$(mktemp)
  if ! pnpm exec supabase db diff --from migrations --to "$ziel" --schema "$SCHEMAS" --strict-coverage \
       --output "$datei" >"$log" 2>&1; then
    echo "FEHLER: supabase db diff ist fehlgeschlagen:" >&2; sed 's/^/    /' "$log" >&2
    rm -f "$datei" "$log"; return 2
  fi
  grep -v -E '^\s*(--.*)?$' "$datei" || true
  rm -f "$datei" "$log"
}

# Abweichungen beim sicherheitsrelevanten Zustand (leer = ok)
sicherheit_pruefen() { psql "$1" -X -v ON_ERROR_STOP=1 -qAt -f scripts/db-sicherheit.sql; }

lokal_url() { eval "$(bash scripts/supabase-env.sh)"; echo "$SUPABASE_DB_URL"; }
psql_lokal() { docker exec -e PGOPTIONS=-cclient_min_messages=error supabase_db_everlast psql -U postgres -v ON_ERROR_STOP=1 -qc "$1"; }

if [ "${1:-}" = "--selbsttest" ]; then
  url=$(lokal_url)
  aufraeumen() {
    psql_lokal 'alter table public.notebooks drop column if exists drift_probe' || true
    psql_lokal 'revoke insert on public.chunks from authenticated' || true
    psql_lokal 'revoke insert on pgmq.q_ingest from ingest_worker' || true
    psql_lokal "update storage.buckets set public = false where id = 'sources'" || true
    psql_lokal 'alter role ingest_worker nobypassrls' || true
    psql_lokal 'revoke ingest_worker from authenticated' || true
    psql_lokal 'revoke select on storage.objects from ingest_worker' || true
  }
  trap aufraeumen EXIT
  [ -z "$(diff_ermitteln "$url")$(sicherheit_pruefen "$url")" ] || {
    echo "FEHLER: Datenbank schon vor dem Selbsttest nicht sauber – erst 'scripts/db-parity.sh' grün bekommen"; exit 1; }
  fehler=0
  for fall in "alter table public.notebooks add column drift_probe text" \
              "grant insert on public.chunks to authenticated" \
              "grant insert on pgmq.q_ingest to ingest_worker" \
              "update storage.buckets set public = true where id = 'sources'" \
              "alter role ingest_worker bypassrls" \
              "grant ingest_worker to authenticated" \
              "grant select on storage.objects to ingest_worker"; do
    psql_lokal "$fall"
    befund=$(diff_ermitteln "$url")              # getrennte Zuweisungen: ein Fehler bricht ab (set -e)
    befund+=$(sicherheit_pruefen "$url")
    aufraeumen
    if [ -z "$befund" ]; then echo "FEHLER: nicht erkannt: $fall"; fehler=1; else echo "ok – erkannt: $fall"; fi
  done
  rest=$(diff_ermitteln "$url")
  rest+=$(sicherheit_pruefen "$url")
  [ -z "$rest" ] || { echo "FEHLER: Datenbank nach dem Selbsttest nicht sauber"; exit 1; }
  exit "$fehler"
fi

case "${1:-}" in
  --ziel) url="${2:?Postgres-URL angeben}" ;;
  "") url=$(lokal_url) ;;
  *) echo "Unbekanntes Argument: $1 (erlaubt: --ziel <url>, --selbsttest)" >&2; exit 2 ;;
esac

befund=$(diff_ermitteln "$url")
if [ -n "$befund" ]; then
  echo "FEHLER: Datenbank weicht von den Migrationen ab:"; echo "$befund" | sed 's/^/    /'
  echo "→ Änderung als Migration ins Repo (supabase migration new …), nie direkt in der Datenbank."
  exit 1
fi
abweichung=$(sicherheit_pruefen "$url")
if [ -n "$abweichung" ]; then
  echo "FEHLER: sicherheitsrelevanter Zustand weicht ab (scripts/db-sicherheit.sql):"
  echo "$abweichung" | sed 's/^/    /'
  exit 1
fi
echo "ok – Datenbank entspricht den Migrationen (Schemas: $SCHEMAS) und den Sicherheitsvorgaben"
