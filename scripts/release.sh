#!/usr/bin/env bash
# Blue/Green-Release des aktuellen Commits (HEAD) in den lokalen Stack.
#
#   1. Images: lokal everlast-web:<sha> und everlast-worker:<sha> bauen, falls nicht vorhanden – oder mit
#      QUELLE=ghcr die in release.yml signierten Images aus GHCR holen und prüfen (Gate Signatur) → Exit 8
#   2. Vorprüfung: Existiert der Stack schon, muss der Plan mit dem aktuellen Stand leer sein und die Routen-Dateien
#      müssen dem Stand entsprechen → sonst Exit 6
#      Migrationen anwenden (Expand/Contract – beide App-Versionen müssen mit dem neuen Schema laufen),
#      Passwort der Worker-Rolle setzen
#   3. Neue Version in der INAKTIVEN Farbe starten; preview.notebook.localhost zeigt darauf. Der Worker (nicht
#      blue/green, kompatibel mit beiden Versionen) wechselt gleich mit – Gate 2 prüft so auch ihn
#      Plan verletzt den Schutz der aktiven Farbe oder scheitert → Exit 6
#      Gate 1: Healthcheck (tofu wartet auf „healthy“)   → Exit 3
#   4. Gate 2: Smoke-Test gegen die Preview               → Exit 4
#   5. Umschalten: notebook.localhost zeigt auf die neue Farbe, die alte läuft weiter (Rollback-Ziel) → sonst Exit 5
# Scheitert ein Schritt, wird der vorherige Soll-Zustand wiederhergestellt; die aktive Farbe wird nie angefasst
# (vor jedem apply per Plan geprüft).
#
# RELEASE_EXTRA_ENV="KEY=wert …" überschreibt Umgebungswerte NUR der neuen Farbe – für den Gate-Negativtest
# (falsche Konfiguration darf nie live gehen). RELEASE_TAG (nur mit QUELLE=ghcr) wählt ein anderes Web-Image als
# <sha> – für den Negativtest des Signatur-Gates.
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/release-lib.sh

[ -z "$(git status --porcelain)" ] || fehler "Working Tree nicht sauber – nur committete Stände werden released"
sha=$(git rev-parse HEAD)

case "${QUELLE:-lokal}" in
  lokal)
    image="everlast-web:$sha"
    worker_image="everlast-worker:$sha"
    for paar in "web:$image" "worker:$worker_image"; do
      schritt "Image ${paar#*:}"
      if ! docker image inspect "${paar#*:}" >/dev/null 2>&1; then
        docker build -q -f "apps/${paar%%:*}/Dockerfile" --build-arg REVISION="$sha" -t "${paar#*:}" . >/dev/null
      fi
    done
    ;;
  ghcr)
    schritt "Gate Signatur: Images aus GHCR, signiert von release.yml auf main für $sha"
    worker_image=$(ghcr_image worker "$sha" "$sha")
    image=$(ghcr_image web "${RELEASE_TAG:-$sha}" "$sha")
    echo "   $image"; echo "   $worker_image"
    ;;
  *) fehler "QUELLE muss lokal oder ghcr sein" ;;
esac

alt=$(stand_lesen)
aktiv=$(jq -r '.active_color // empty' <<<"$alt")
# Auch ohne aktive Farbe im Stand, solange der State Ressourcen kennt (z. B. Stand-Datei verloren, Stack läuft)
# (kein grep -q: bricht die Pipe früh ab, tofu bekäme SIGPIPE und pipefail meldete Fehler)
if [ -n "$aktiv" ] || [ -n "$(bash scripts/tofu.sh state list 2>/dev/null | grep 'docker_container\.' || true)" ]; then
  schritt "Vorprüfung: Stack entspricht dem Release-Stand"
  stack_unveraendert
fi

schritt "Migrationen anwenden"
pnpm exec supabase migration up >/dev/null
bash scripts/worker-passwort.sh

# Soll-Zustand fortschreiben: neue Farbe bekommt Image und Umgebung, preview zeigt auf sie
ziel=$( [ "$aktiv" = blue ] && echo green || echo blue )
env_json=$(app_env "$sha")
for paar in ${RELEASE_EXTRA_ENV:-}; do
  env_json=$(jq --arg k "${paar%%=*}" --arg v "${paar#*=}" '.[$k] = $v' <<<"$env_json")
done
# Worker: läuft ab jetzt mit dem neuen Image; je Farbe gemerkt, damit rollback.sh das passende zurückholt
neu=$(jq --arg z "$ziel" --arg img "$image" --argjson env "$env_json" --arg w "$worker_image" \
  '.colors[$z] = {image: $img, env: $env, worker_image: $w} | .preview_color = $z | .worker_image = $w' <<<"$alt")

schritt "Farbe $ziel starten (aktiv bleibt: ${aktiv:-keine})"
stand_schreiben "$neu"
rc=0; anwenden "${aktiv:-}" || rc=$?
case "$rc" in
  0) ;;
  12) zurueck_zu "$alt" "${aktiv:-}"; fehler "Gate 1 – apply fehlgeschlagen (u. a. Health: $ziel nicht gesund geworden)" 3 ;;
  *) zurueck_zu "$alt" "${aktiv:-}" "$rc"; fehler "Plan fehlgeschlagen oder würde laufende Container ändern (Code $rc)" 6 ;;
esac
# Auch wenn der Plan nichts zu tun hatte (z. B. derselbe Stand erneut released): Ziel muss gesund sein
[ "$(gesundheit "$ziel")" = healthy ] || { zurueck_zu "$alt" "${aktiv:-}"; fehler "Gate 1 (Health) – $ziel ist nicht gesund" 3; }

schritt "Gate 2: Smoke-Test gegen die Preview"
# Modelle zuerst (beim ersten Mal ein Download); ohne sie kann der Smoke-Test nicht bestehen
if ! bash scripts/llm-bereit.sh || ! bash scripts/smoke.sh "http://preview.notebook.localhost"; then
  zurueck_zu "$alt" "${aktiv:-}"; fehler "Gate 2 (Smoke) – Preview $ziel besteht den Smoke-Test nicht" 4
fi

schritt "Umschalten auf $ziel"
umgeschaltet=$(jq --arg z "$ziel" --arg a "${aktiv:-}" \
  '.active_color = $z | .preview_color = (if $a == "" then null else $a end)' <<<"$neu")
stand_schreiben "$umgeschaltet"
rc=0; anwenden alle || rc=$?
[ "$rc" = 0 ] || { zurueck_zu "$neu" alle "$rc"; fehler "Umschalten fehlgeschlagen (Code $rc) – $ziel bleibt Preview" 5; }
# Antwortet danach nicht die neue Farbe, zurückschalten (Subshell: farbe_pruefen beendet sonst das Skript)
( farbe_pruefen "$ziel" ) || { zurueck_zu "$neu" alle; fehler "notebook.localhost liefert nach dem Umschalten nicht $ziel – zurückgeschaltet" 5; }
echo "ok – $sha läuft als $ziel auf http://notebook.localhost:$HTTP_PORT${aktiv:+ (Rollback-Ziel: $aktiv)}"
