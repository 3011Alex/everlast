#!/bin/sh
# Migrationen aus supabase/migrations einspielen – wie `supabase db push`: als Rolle postgres, jede Datei in einer
# Transaktion, Stand in supabase_migrations.schema_migrations. Danach das Passwort des Workers (SCRAM-Hash aus
# deploy/schluessel.sh; der Klartext kommt nie in die Datenbank, siehe scripts/worker-passwort.sh).
set -eu
export PGPASSWORD="$POSTGRES_PASSWORD" PGUSER=postgres PGDATABASE=postgres
sql() { psql -v ON_ERROR_STOP=1 -q -X "$@"; }

sql <<'SQL'
create schema if not exists supabase_migrations;
create table if not exists supabase_migrations.schema_migrations (version text primary key, statements text[], name text);
SQL

for datei in /konfig/repo/supabase/migrations/*.sql; do
  name=$(basename "$datei" .sql)
  version=${name%%_*}
  case "$version" in *[!0-9]*|'') echo "Unerwarteter Dateiname: $datei"; exit 1 ;; esac
  if [ "$(sql -At -c "select 1 from supabase_migrations.schema_migrations where version = '$version'")" = 1 ]; then
    continue
  fi
  echo "Migration $name"
  sql --single-transaction -f "$datei" \
    -c "insert into supabase_migrations.schema_migrations (version, name) values ('$version', '${name#*_}')"
done

case "$WORKER_DB_SCRAM" in SCRAM-SHA-256\$*) ;; *) echo "WORKER_DB_SCRAM ist kein SCRAM-Hash"; exit 1 ;; esac
sql -v hash="$WORKER_DB_SCRAM" <<'SQL'
alter role ingest_worker with login password :'hash';
SQL
echo "ok – Migrationen aktuell"
