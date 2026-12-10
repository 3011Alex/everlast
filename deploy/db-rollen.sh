#!/bin/sh
# Passwörter der Supabase-Dienstrollen setzen (wie roles.sql im offiziellen Self-Hosting-Setup). Läuft vor auth,
# rest und storage bei jedem Start der App, idempotent. Das Image legt die Rollen ohne Passwort an; nur supabase_admin
# und postgres bekommen POSTGRES_PASSWORD.
#
# Die Postgres-Konfiguration des Images protokolliert DDL (log_statement = ddl): ALTER ROLE … PASSWORD stünde im
# Klartext im Log und in pg_stat_statements. Deshalb beides für diese Sitzung abschalten (nur als Superuser möglich).
set -eu
export PGPASSWORD="$POSTGRES_PASSWORD" PGUSER=supabase_admin PGDATABASE=postgres
psql -v ON_ERROR_STOP=1 -q -v pw="$POSTGRES_PASSWORD" <<'SQL'
set log_statement = 'none';
set pg_stat_statements.track_utility = off;
alter role authenticator with password :'pw';
alter role supabase_auth_admin with password :'pw';
alter role supabase_storage_admin with password :'pw';
SQL
echo "ok – Rollen-Passwörter gesetzt"
