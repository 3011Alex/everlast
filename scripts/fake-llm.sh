#!/usr/bin/env bash
# Startet das Test-Double mit Ollama-API (tests/fake-ollama) im Docker-Netz der Supabase und stellt den Stack per
# llm.auto.tfvars.json (gitignored) darauf um. Für CI/e2e und solange kein echtes Modell gebraucht wird.
# Eine eigene LLM-Konfiguration (z. B. eigener Server) wird nicht überschrieben.
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/release-lib.sh

llm_conf="$LIVE/llm.auto.tfvars.json"
if [ -f "$llm_conf" ] && ! grep -q everlast-fake-llm "$llm_conf"; then
  fehler "$llm_conf existiert mit eigener Konfiguration – nicht überschrieben (für den Fake bitte beiseitelegen)"
fi
docker rm -f everlast-fake-llm >/dev/null 2>&1 || true
docker run -d --name everlast-fake-llm --network supabase_network_everlast --restart unless-stopped \
  --read-only --user 65534:65534 --cap-drop ALL --security-opt no-new-privileges:true \
  -e FAKE_EMBED_LATENZ_MS="${FAKE_EMBED_LATENZ_MS:-0}" \
  -v "$PWD/tests/fake-ollama:/app:ro" \
  node:26-trixie-slim@sha256:0266f6c9d930c7e62881a56f737231ea23fc02b0e96703da0784a09032f71389 \
  node /app/server.js >/dev/null
echo '{"llm_base_url": "http://everlast-fake-llm:11434", "embed_model": "fake", "chat_model": "fake"}' >"$llm_conf"
echo "ok – Fake-LLM läuft (everlast-fake-llm), $llm_conf zeigt darauf"
