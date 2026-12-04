#!/usr/bin/env bash
# Ende-zu-Ende-Nachweis des Release-Prozesses (CI-Job e2e, lokal: make e2e). Setzt den lokalen Stack neu auf.
#   1. Erstes Release (blau)
#   2. Zweites Release (grün) unter paralleler Last: 0 fehlgeschlagene Requests, genau ein Farbwechsel,
#      blau unangetastet
#   3. Rollback unter Last: 0 Fehler, zurück auf blau, Worker auf dem Image von blau
#   4. Drift: Container am IaC vorbei gelöscht → plan erkennt es → apply behebt es
#   5. Gate-Negativtest: falsche Konfiguration scheitert am Health-Gate, aktive Farbe bleibt, Stand wiederhergestellt
#   6. Vorprüfung: Stand passt nicht zum Stack (abgebrochenes Release) → Release bricht ab, nichts geändert
#   7. Schutzprüfung: Plan, der die aktive Farbe oder ihre Route ändern würde, wird abgelehnt
#   8. Routen-Datei am IaC vorbei geändert → Vorprüfung bricht ab, -replace behebt es
#   9. Nur mit QUELLE=ghcr (release.yml): Gate Signatur weist ein unsigniertes Image und eine Signatur für einen
#      anderen Commit ab, nichts geändert
# Beide Releases nutzen dasselbe Image (CI kennt nur einen Commit) – geprüft wird der Mechanismus.
# Jedes Release-Gate 2 (smoke.sh) prüft dabei auch den Ingest Ende zu Ende (Edge Function → Queue → Worker).
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/release-lib.sh

tofu_plan_exit() { local rc=0; bash scripts/tofu.sh plan -input=false -detailed-exitcode "$@" >/dev/null || rc=$?; echo "$rc"; }
idempotent() { [ "$(tofu_plan_exit)" = 0 ] || fehler "Plan nach $1 nicht leer – IaC und Wirklichkeit weichen ab"; }
container_id() { docker inspect -f '{{.Id}}' "everlast-web-$1"; }

# Last gegen notebook.localhost: mehrere parallele Schleifen, damit beim Umschalten ständig Requests in Arbeit
# sind (ein abgebrochener laufender Request fiele auf). Jede Antwort wird mit Farbe, Status und Uhrzeit
# protokolliert (Uhrzeit: Fehlantworten lassen sich so einem Schritt im Log zuordnen).
LAST_SCHLEIFEN=4
LAST_DIR=$(mktemp -d); LAST_PIDS=()
trap 'touch "$LAST_DIR/stop"; wait "${LAST_PIDS[@]}" 2>/dev/null; rm -rf "$LAST_DIR"' EXIT
last_start() {
  rm -f "$LAST_DIR"/*; LAST_PIDS=()
  for i in $(seq 1 "$LAST_SCHLEIFEN"); do
    ( while [ ! -e "$LAST_DIR/stop" ]; do
        antwort=$(curl_lokal -s --max-time 5 -w ' %{http_code}' http://notebook.localhost/api/health || true)
        farbe=$(jq -r '.color // "-"' <<<"${antwort% *}" 2>/dev/null || true)
        echo "${farbe:--} ${antwort##* } $(date -u +%T.%3N)"
      done ) >"$LAST_DIR/schleife-$i.log" &
    LAST_PIDS+=($!)
  done
  # Ein langsamer Request (Upload über ~60 s) überspannt beim Rollback den Umschaltmoment: Er muss vollständig
  # beantwortet werden, obwohl mitten darin die Route wechselt. Antwort: 303 (Login ohne gültige Daten). Die
  # Endzeit belegt, dass er nach dem Umschalten noch offen war.
  ( head -c 61440 /dev/zero | tr '\0' a \
      | curl_lokal -s -o /dev/null -w '%{http_code}' --max-time 120 --limit-rate 1k --data-binary @- \
          -H 'Content-Type: application/x-www-form-urlencoded' http://notebook.localhost/auth/login \
      >"$LAST_DIR/langsam.code" || true
    date +%s.%N >"$LAST_DIR/langsam.ende" ) &
  LAST_PIDS+=($!)
  sleep 2
}
# $1 = Farbe vorher, $2 = Farbe nachher. Jede Schleife muss genau einen Wechsel sehen, keine einzige Fehlantwort.
# $3 (optional) = Zeitpunkt nach dem Umschalten: Der langsame Request muss danach geendet haben – sonst hat er den
# Umschaltmoment nicht überspannt.
last_pruefen() {
  sleep 3; touch "$LAST_DIR/stop"; wait "${LAST_PIDS[@]}"; LAST_PIDS=()
  local gesamt fehlerhaft log folge
  gesamt=$(cat "$LAST_DIR"/schleife-*.log | wc -l)
  fehlerhaft=$(cat "$LAST_DIR"/schleife-*.log | awk '$2 != 200' | wc -l)
  echo "   $gesamt Requests in $LAST_SCHLEIFEN parallelen Schleifen, $fehlerhaft fehlgeschlagen"
  [ "$gesamt" -ge 200 ] || fehler "zu wenige Requests ($gesamt) für eine Aussage"
  [ "$fehlerhaft" -eq 0 ] || { echo "   Fehlantworten (Farbe Status Uhrzeit UTC):" >&2
    cat "$LAST_DIR"/schleife-*.log | awk '$2 != 200' | sort -k3 | head -20 >&2
    fehler "fehlgeschlagene Requests beim Umschalten"; }
  [ "$(cat "$LAST_DIR/langsam.code")" = 303 ] \
    || fehler "langsamer Request beim Umschalten abgebrochen (Status $(cat "$LAST_DIR/langsam.code"))"
  if [ -n "${3:-}" ]; then
    local abstand
    abstand=$(awk -v ende="$(cat "$LAST_DIR/langsam.ende")" -v um="$3" 'BEGIN { printf "%.1f", ende - um }')
    echo "   langsamer Request endete $abstand s nach dem Umschalten"
    awk -v a="$abstand" 'BEGIN { exit !(a > 0) }' \
      || fehler "langsamer Request endete vor dem Umschalten ($abstand s) – Nachweis ohne Aussage"
  fi
  for log in "$LAST_DIR"/schleife-*.log; do
    folge=$(awk '{print $1}' "$log" | uniq | paste -sd' ')
    [ "$folge" = "$1 $2" ] || fehler "erwartet genau einen Wechsel $1 → $2, gesehen: $folge ($(basename "$log"))"
  done
}

schritt "Ausgangslage: Stack leer, Fake-LLM statt Ollama"
bash scripts/tofu.sh destroy -input=false -auto-approve >/dev/null
rm -f "$STAND"
# Deterministisches Test-Double statt echtem Modell (Gate 2 verarbeitet eine Quelle und prüft das Zitat). Eine
# vorherige LLM-Konfiguration kommt am Ende zurück; der Stack läuft dann aber noch mit dem Fake (Hinweis unten).
llm_conf="$LIVE/llm.auto.tfvars.json"
llm_vorher="$LIVE/.runtime/llm-vorher.json" # gitignoriert, überlebt auch einen harten Abbruch (dann ohne Trap)
mkdir -p "$LIVE/.runtime"
if [ -f "$llm_vorher" ]; then mv "$llm_vorher" "$llm_conf"; fi # Sicherung eines abgebrochenen Laufs zuerst zurück
if [ -f "$llm_conf" ]; then mv "$llm_conf" "$llm_vorher"; fi
llm_zurueck() {
  if [ -f "$llm_vorher" ]; then mv "$llm_vorher" "$llm_conf"; else rm -f "$llm_conf"; fi
  echo "Hinweis: Der Stack läuft mit dem Fake-LLM. Eigenes Modell wieder aktivieren: make up && make release" >&2
}
trap 'touch "$LAST_DIR/stop"; wait "${LAST_PIDS[@]}" 2>/dev/null; llm_zurueck; rm -rf "$LAST_DIR"' EXIT
bash scripts/fake-llm.sh >/dev/null

schritt "1. Erstes Release"
bash scripts/release.sh
farbe_pruefen blue
idempotent "erstem Release"

schritt "2. Zweites Release unter Last"
blau_vorher=$(container_id blue)
last_start
bash scripts/release.sh
last_pruefen blue green
[ "$(container_id blue)" = "$blau_vorher" ] || fehler "Release hat die aktive Farbe (blau) ersetzt"
idempotent "zweitem Release"

schritt "3. Rollback unter Last, Worker zurück auf das Image der Ziel-Farbe"
# Beide Releases nutzen dasselbe Worker-Image – für den Nachweis bekommt blau ein eigenes Tag
docker tag "$(jq -r .worker_image <<<"$(stand_lesen)")" everlast-worker:e2e-vorher
stand_schreiben "$(jq '.colors.blue.worker_image = "everlast-worker:e2e-vorher"' <<<"$(stand_lesen)")"
last_start
bash scripts/rollback.sh
last_pruefen green blue "$(date +%s.%N)"
[ "$(docker inspect -f '{{.Config.Image}}' everlast-worker-1)" = everlast-worker:e2e-vorher ] \
  || fehler "Worker läuft nach dem Rollback nicht mit dem Image der Ziel-Farbe"
idempotent "Rollback"

schritt "4. Drift: Preview-Container am IaC vorbei gelöscht"
docker rm -f everlast-web-green >/dev/null
[ "$(tofu_plan_exit)" = 2 ] || fehler "Drift nicht erkannt"
bash scripts/tofu.sh plan -input=false -no-color | grep -q 'Plan: 1 to add, 0 to change, 0 to destroy' \
  || fehler "Plan sollte genau den gelöschten Container neu anlegen"
bash scripts/tofu.sh apply -input=false -auto-approve >/dev/null
idempotent "Drift-Behebung"
curl_lokal -fsS --max-time 5 http://preview.notebook.localhost/api/health >/dev/null || fehler "Preview nach Drift-Behebung nicht gesund"
farbe_pruefen blue

schritt "5. Gate-Negativtest: falscher Supabase-Schlüssel"
stand_vorher=$(stand_lesen)
rc=0; RELEASE_EXTRA_ENV="SUPABASE_PUBLISHABLE_KEY=falsch" bash scripts/release.sh || rc=$?
[ "$rc" = 3 ] || fehler "Release hätte am Health-Gate (Exit 3) scheitern müssen, Exit war $rc"
farbe_pruefen blue
[ "$(stand_lesen)" = "$stand_vorher" ] || fehler "Release-Stand nach gescheitertem Release nicht wiederhergestellt"
idempotent "gescheitertem Release"
curl_lokal -fsS --max-time 5 http://preview.notebook.localhost/api/health >/dev/null || fehler "Rollback-Ziel nach gescheitertem Release nicht gesund"

schritt "6. Vorprüfung: Stand passt nicht zum Stack (wie nach abgebrochenem Release)"
stand_vorher=$(stand_lesen); blau_vorher=$(container_id blue)
stand_schreiben "$(jq '.active_color = .preview_color | .preview_color = "blue"' <<<"$stand_vorher")"
rc=0; bash scripts/release.sh 2>"$LAST_DIR/vorpruefung.err" || rc=$?
stand_schreiben "$stand_vorher"
[ "$rc" = 6 ] && grep -q 'Stack weicht vom Release-Stand ab' "$LAST_DIR/vorpruefung.err" \
  || { cat "$LAST_DIR/vorpruefung.err" >&2; fehler "Release hätte an der Vorprüfung (Exit 6) scheitern müssen, Exit war $rc"; }
[ "$(container_id blue)" = "$blau_vorher" ] || fehler "Vorprüfung: aktive Farbe wurde ersetzt"
farbe_pruefen blue
idempotent "Vorprüfung"

schritt "7. Schutzprüfung: Plan, der die aktive Farbe ändern würde, wird abgelehnt"
stand_schreiben "$(jq '.colors.blue.env.SCHUTZTEST = "1"' <<<"$stand_vorher")"
rc=0; anwenden blue 2>/dev/null || rc=$?
stand_schreiben "$stand_vorher"
[ "$rc" = 11 ] || fehler "Schutzprüfung hätte den Plan ablehnen müssen (Code 11), Code war $rc"
[ "$(container_id blue)" = "$blau_vorher" ] || fehler "Schutzprüfung: aktive Farbe wurde ersetzt"
# Auch die Route der aktiven Farbe ändert sich nur beim Umschalten (geschützt = „alle“)
stand_schreiben "$(jq '.active_color = "green" | .preview_color = "blue"' <<<"$stand_vorher")"
rc=0; anwenden blue 2>/dev/null || rc=$?
stand_schreiben "$stand_vorher"
[ "$rc" = 11 ] || fehler "Schutzprüfung hätte das Umbiegen der aktiven Route ablehnen müssen (Code 11), Code war $rc"
farbe_pruefen blue
idempotent "Schutzprüfung"

schritt "8. Vorprüfung: Routen-Datei am IaC vorbei geändert"
# Den Inhalt sieht der Plan nicht – die Vorprüfung vergleicht ihn mit dem Stand. Die Preview-Route, damit der
# Verkehr auf notebook.localhost unberührt bleibt.
printf blue >"$LIVE/.runtime/caddy/preview"
rc=0; bash scripts/release.sh 2>"$LAST_DIR/route.err" || rc=$?
[ "$rc" = 6 ] && grep -q 'Route „preview“' "$LAST_DIR/route.err" \
  || { cat "$LAST_DIR/route.err" >&2; fehler "Release hätte an der Routen-Prüfung (Exit 6) scheitern müssen, Exit war $rc"; }
[ "$(container_id blue)" = "$blau_vorher" ] || fehler "Routen-Prüfung: aktive Farbe wurde ersetzt"
bash scripts/tofu.sh apply -input=false -auto-approve -replace='module.stack.terraform_data.route["preview"]' >/dev/null
[ "$(jq -r .color <<<"$(curl_lokal -fsS --max-time 5 http://preview.notebook.localhost/api/health)")" = green ] \
  || fehler "Preview-Route nach -replace nicht wiederhergestellt"
idempotent "Routen-Behebung"

if [ "${QUELLE:-lokal}" = ghcr ]; then
  schritt "9. Gate Signatur: unsigniertes Image und Signatur eines anderen Commits"
  stand_vorher=$(stand_lesen)
  rc=0; RELEASE_TAG="$TAG_UNSIGNIERT" bash scripts/release.sh 2>"$LAST_DIR/signatur.err" || rc=$?
  [ "$rc" = 8 ] && grep -q 'Gate Signatur' "$LAST_DIR/signatur.err" \
    || { cat "$LAST_DIR/signatur.err" >&2; fehler "unsigniertes Image hätte am Gate Signatur (Exit 8) scheitern müssen, Exit war $rc"; }
  [ "$(stand_lesen)" = "$stand_vorher" ] || fehler "Gate Signatur: Release-Stand verändert"
  [ "$(container_id blue)" = "$blau_vorher" ] || fehler "Gate Signatur: aktive Farbe wurde ersetzt"
  farbe_pruefen blue
  idempotent "Gate Signatur"
  # Gültig signiertes Image, aber als Beleg für einen anderen Commit: abgewiesen. Gegenprobe mit dem richtigen
  # Commit, damit die Ablehnung nicht an etwas anderem liegt (Netz, Anmeldung).
  ref=$(jq -r '.colors.blue.image' <<<"$stand_vorher")
  ! signatur_pruefen "$ref" 0000000000000000000000000000000000000000 || fehler "Signatur eines anderen Commits akzeptiert"
  signatur_pruefen "$ref" "$(git rev-parse HEAD)" || fehler "Gegenprobe: gültige Signatur von $ref nicht erkannt"
fi

echo "ok – Release, Umschalten ohne Fehler, Rollback, Drift, Gate-Negativtest, Vor-, Schutz- und Routen-Prüfung${QUELLE:+ (Quelle: $QUELLE)} nachgewiesen"
