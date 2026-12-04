#!/usr/bin/env bash
# Ingest-Tests: Edge Function (deno test + echte Nutzer-Tokens) und Worker (echte DB/Storage, Fake-LLM).
# Laufende Worker des lokalen Stacks werden solange angehalten – sie würden sonst die Test-Nachrichten abholen.
set -euo pipefail
cd "$(dirname "$0")/.."
(cd supabase/functions/register-source && deno test --frozen)
pnpm --filter @everlast/worker test
bash scripts/worker-passwort.sh
mapfile -t laufend < <(docker ps -q --filter name=^everlast-worker-)
trap '[ "${#laufend[@]}" -eq 0 ] || docker start "${laufend[@]}" >/dev/null' EXIT
[ "${#laufend[@]}" -eq 0 ] || docker stop "${laufend[@]}" >/dev/null
eval "$(bash scripts/supabase-env.sh)"
pnpm --filter @everlast/ingest-tests test
