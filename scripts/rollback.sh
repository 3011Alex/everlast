#!/usr/bin/env bash
# Rollback: notebook.localhost zurück auf die vorherige Farbe (läuft nach jedem Release als Preview weiter).
# Schaltet nur um, wenn die Ziel-Farbe gesund ist. Die Datenbank wird NICHT zurückgedreht – deshalb gilt für
# Migrationen Expand/Contract (siehe docs/runbooks/rollback.md).
# Danach – getrennt – geht der Worker auf das Image, mit dem die Ziel-Farbe released wurde. Scheitert das (z. B.
# Image gelöscht), bleibt der Rollback der App bestehen: Exit 7.
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/release-lib.sh

stand=$(stand_lesen)
aktiv=$(jq -r '.active_color // empty' <<<"$stand")
ziel=$(jq -r '.preview_color // empty' <<<"$stand")
[ -n "$aktiv" ] && [ -n "$ziel" ] || fehler "Kein Rollback-Ziel: es läuft nur eine Farbe"
status=$(gesundheit "$ziel")
[ "$status" = healthy ] || fehler "Rollback-Ziel $ziel ist nicht gesund ($status)"

stack_unveraendert

schritt "Rollback: $aktiv → $ziel"
umgeschaltet=$(jq '.active_color = .preview_color | .preview_color = $a' --arg a "$aktiv" <<<"$stand")
stand_schreiben "$umgeschaltet"
rc=0; anwenden alle || rc=$?
[ "$rc" = 0 ] || { zurueck_zu "$stand" alle "$rc"; fehler "Rollback fehlgeschlagen (Code $rc) – $aktiv bleibt aktiv"; }
# Antwortet danach nicht die Ziel-Farbe, zurücknehmen (Subshell: farbe_pruefen beendet sonst das Skript)
( farbe_pruefen "$ziel" ) || { zurueck_zu "$stand" alle; fehler "notebook.localhost liefert nach dem Rollback nicht $ziel – zurückgenommen"; }
echo "ok – $ziel ist wieder aktiv; $aktiv bleibt als Preview erreichbar"

worker=$(jq -r --arg z "$ziel" '.colors[$z].worker_image // empty' <<<"$stand")
if [ -n "$worker" ] && [ "$worker" != "$(jq -r '.worker_image // empty' <<<"$stand")" ]; then
  schritt "Worker → $worker"
  docker image inspect "$worker" >/dev/null 2>&1 \
    || fehler "Worker-Image $worker fehlt – App ist zurückgerollt, Worker läuft unverändert (docs/runbooks/rollback.md)" 7
  stand_schreiben "$(jq --arg w "$worker" '.worker_image = $w' <<<"$umgeschaltet")"
  rc=0; anwenden alle || rc=$?
  [ "$rc" = 0 ] || { zurueck_zu "$umgeschaltet" alle "$rc"
    fehler "Worker-Rollback fehlgeschlagen (Code $rc) – App ist zurückgerollt, Worker läuft unverändert" 7; }
  echo "ok – Worker läuft mit $worker"
fi
