#!/usr/bin/env bash
# Rollback: notebook.localhost zurück auf die vorherige Farbe (läuft nach jedem Release als Preview weiter).
# Schaltet nur um, wenn die Ziel-Farbe gesund ist. Die Datenbank wird NICHT zurückgedreht – deshalb gilt für
# Migrationen Expand/Contract (siehe docs/runbooks/rollback.md).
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
stand_schreiben "$(jq '.active_color = .preview_color | .preview_color = $a' --arg a "$aktiv" <<<"$stand")"
rc=0; anwenden alle || rc=$?
[ "$rc" = 0 ] || { zurueck_zu "$stand" alle "$rc"; fehler "Rollback fehlgeschlagen (Code $rc) – $aktiv bleibt aktiv"; }
# Antwortet danach nicht die Ziel-Farbe, zurücknehmen (Subshell: farbe_pruefen beendet sonst das Skript)
( farbe_pruefen "$ziel" ) || { zurueck_zu "$stand" alle; fehler "notebook.localhost liefert nach dem Rollback nicht $ziel – zurückgenommen"; }
echo "ok – $ziel ist wieder aktiv; $aktiv bleibt als Preview erreichbar"
