#!/usr/bin/env bash
# Sorgt dafür, dass der lokale Ollama-Container die konfigurierten Modelle hat – nur wenn die App ihn nutzt
# (bei Fake-LLM oder eigenem Server ist nichts zu tun; Fehler dort zeigt der Smoke-Test).
# Beim ersten Mal lädt er einige GB. Für die Standardmodelle wird die ID gegen infra/live/local/llm-standard.json
# geprüft: Ein neu veröffentlichter Tag fiele sonst nicht auf – beim Embedding-Modell hieße das, neue Fragen
# passen nicht mehr zu den gespeicherten Abschnitten.
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/release-lib.sh

konf=$(llm_konfig)
[ "$(jq -r .llm_base_url <<<"$konf")" = "$OLLAMA_URL" ] || exit 0

for modell in $(jq -r '.embed_model, .chat_model' <<<"$konf"); do
  if ! docker exec everlast-ollama ollama show "$modell" >/dev/null 2>&1; then
    schritt "Modell $modell laden (einmalig, kann einige Minuten dauern)"
    docker exec everlast-ollama ollama pull "$modell" >/dev/null
  fi
  erwartet=$(jq -r --arg m "$modell" '.modell_ids[$m] // empty' "$LIVE/llm-standard.json")
  [ -n "$erwartet" ] || continue
  ist=$(docker exec everlast-ollama ollama list | awk -v m="$modell" '$1 == m || $1 == m ":latest" { print $2 }')
  [ "$ist" = "$erwartet" ] \
    || fehler "Modell $modell hat die ID ${ist:-?} statt $erwartet (llm-standard.json) – Tag neu veröffentlicht? Prüfen und ID bewusst anpassen"
done
