#!/usr/bin/env bash
# Setzt das Login-Passwort der Datenbank-Rolle ingest_worker in der LOKALEN Supabase (idempotent).
# Nötig nach jedem frischen `supabase start` bzw. `db reset`; release.sh und `make up` rufen es auf.
#
# Postgres bekommt nur den SCRAM-SHA-256-Hash (clientseitig berechnet): Ein Klartext-Passwort in ALTER ROLE
# landete im Server-Log (lokale Supabase: log_statement = ddl) und in pg_stat_statements.
# Cloud: Passwort aus dem Secret Store, gesetzt per Migration-Pipeline – nicht über dieses Skript.
set -euo pipefail
cd "$(dirname "$0")/.."
datei=infra/live/local/.runtime/worker-db-passwort
mkdir -p "$(dirname "$datei")" && chmod 700 "$(dirname "$datei")"
# Gleiche Datei wie scripts/tofu.sh (wer zuerst läuft, legt sie an)
[ -s "$datei" ] || (umask 077 && openssl rand -hex 32 >"$datei")

verifier=$(node --input-type=module -e '
  import { createHash, createHmac, pbkdf2Sync, randomBytes } from "node:crypto";
  import { readFileSync } from "node:fs";
  const passwort = readFileSync(0, "utf8").trim();
  const salz = randomBytes(16), runden = 4096;
  const schluessel = pbkdf2Sync(passwort, salz, runden, 32, "sha256");
  const hmac = (k, t) => createHmac("sha256", k).update(t).digest();
  const stored = createHash("sha256").update(hmac(schluessel, "Client Key")).digest();
  const server = hmac(schluessel, "Server Key");
  console.log(`SCRAM-SHA-256$${runden}:${salz.toString("base64")}$${stored.toString("base64")}:${server.toString("base64")}`);
' <"$datei")

printf "alter role ingest_worker with login password '%s';\n" "$verifier" \
  | docker exec -i supabase_db_everlast psql -v ON_ERROR_STOP=1 -q -U postgres -d postgres
