#!/usr/bin/env bash
# Erzeugt die Geheimnisse für den Live-Aufbau (deploy/docker-compose.truenas.yml) und gibt sie NUR im Terminal aus –
# zum Einsetzen in die TrueNAS-App, nie in eine Datei im Repo. Jeder Lauf erzeugt neue Werte.
#   POSTGRES_PASSWORD   Datenbank (postgres, supabase_admin und die Dienstrollen); hex, damit es in URLs passt
#   JWT_SECRET          signiert alle Tokens (Auth, PostgREST, Storage prüfen damit)
#   ANON_KEY            öffentlicher Schlüssel (Rolle anon), signiert mit JWT_SECRET
#   SERVICE_ROLE_KEY    Admin-Schlüssel (Rolle service_role): umgeht RLS – nur Edge Function, Storage, Betreiber
#   WORKER_DB_PASSWORD  Login der Rolle ingest_worker (Worker) und WORKER_DB_SCRAM, ihr Hash für migrate.sh
# Ausgabe schon für die Compose-Datei maskiert: „$“ als „$$“ (sonst hielte Compose es für eine Variable).
set -euo pipefail
node --input-type=module <<'JS'
import { createHash, createHmac, pbkdf2Sync, randomBytes } from 'node:crypto';

const hex = (n) => randomBytes(n).toString('hex');
const b64url = (x) => Buffer.from(x).toString('base64url');
const jwtSecret = hex(32);
const jetzt = Math.floor(Date.now() / 1000);
const jwt = (role) => {
  const kopf = b64url(JSON.stringify({ alg: 'HS256', typ: 'JWT' }));
  const inhalt = b64url(JSON.stringify({ role, iss: 'supabase', iat: jetzt, exp: jetzt + 5 * 365 * 24 * 3600 }));
  const signatur = createHmac('sha256', jwtSecret).update(`${kopf}.${inhalt}`).digest('base64url');
  return `${kopf}.${inhalt}.${signatur}`;
};
// SCRAM-SHA-256 wie scripts/worker-passwort.sh: Postgres bekommt nur den Hash
const scram = (passwort) => {
  const salz = randomBytes(16), runden = 4096;
  const schluessel = pbkdf2Sync(passwort, salz, runden, 32, 'sha256');
  const hmac = (k, t) => createHmac('sha256', k).update(t).digest();
  const stored = createHash('sha256').update(hmac(schluessel, 'Client Key')).digest();
  return `SCRAM-SHA-256$${runden}:${salz.toString('base64')}$${stored.toString('base64')}:${hmac(schluessel, 'Server Key').toString('base64')}`;
};
const workerPasswort = hex(32);

for (const [name, wert] of Object.entries({
  POSTGRES_PASSWORD: hex(32),
  JWT_SECRET: jwtSecret,
  ANON_KEY: jwt('anon'),
  SERVICE_ROLE_KEY: jwt('service_role'),
  WORKER_DB_PASSWORD: workerPasswort,
  WORKER_DB_SCRAM: scram(workerPasswort),
})) console.log(`PASTE_${name} → ${wert.replaceAll('$', '$$$$')}`);
JS
