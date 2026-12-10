#!/usr/bin/env bash
# Baut den Live-Aufbau (deploy/docker-compose.truenas.yml) mit frischen Test-Schlüsseln nach und prüft ihn:
# smoke.sh Ende zu Ende (Migrationen, Auth, Storage, Edge Function, Worker, Chat mit „wartet“-Hinweis) und die
# Abschottung (Ausgang zum LLM nur für Inferenz, Web-App ohne Internet). Danach wird alles wieder entfernt
# (BEHALTEN=1: stehen lassen). Images: WEB_IMAGE/WORKER_IMAGE, sonst lokal gebaut.
set -euo pipefail
cd "$(dirname "$0")/.."
export HTTP_PORT=3015 # Host-Port der App (wie auf dem NAS); curl_lokal und smoke.sh gehen darüber
source scripts/release-lib.sh

projekt=everlast-live-test
tmp=$(mktemp -d)
compose() { docker compose -p "$projekt" --project-directory . -f "$tmp/compose.yml" -f deploy/test/override.yml "$@"; }
aufraeumen() {
  local status=$?
  if [ "$status" != 0 ] && [ -f "$tmp/compose.yml" ]; then
    compose ps -a || true
    for d in konfig db-rollen migrate auth storage functions web worker caddy; do
      echo "── $d"; compose logs --tail 40 "$d" 2>&1 || true
    done
  fi
  [ "${BEHALTEN:-}" = 1 ] || compose down -v --remove-orphans >/dev/null 2>&1 || true
  if [ "${BEHALTEN:-}" = 1 ]; then echo "Compose-Datei: $tmp/compose.yml"; else rm -rf "$tmp"; fi
}
trap aufraeumen EXIT

if [ -z "${WEB_IMAGE:-}" ]; then
  schritt "Images bauen"
  for app in web worker; do docker build -q -f "apps/$app/Dockerfile" -t "everlast-$app:live-test" . >/dev/null; done
  export WEB_IMAGE=everlast-web:live-test WORKER_IMAGE=everlast-worker:live-test
fi

schritt "Compose-Datei mit Test-Schlüsseln füllen (wie von Hand in der TrueNAS-App)"
inhalt=$(cat deploy/docker-compose.truenas.yml)
while IFS= read -r zeile; do
  name=${zeile%% → *} wert=${zeile#* → }
  inhalt=${inhalt//"$name"/"$wert"}
  [ "$name" = PASTE_SERVICE_ROLE_KEY ] && service_key=$wert
done < <(bash deploy/schluessel.sh)
inhalt=${inhalt//PASTE_LLM_ZIEL/http://fake-llm:11434}
inhalt=${inhalt//PASTE_COMMIT/live-test}
! grep -o 'PASTE_[A-Z][A-Z_]*' <<<"$inhalt" || fehler "Platzhalter ohne Wert"
printf '%s\n' "$inhalt" >"$tmp/compose.yml"

schritt "Starten"
compose up -d --wait --wait-timeout 300

schritt "Abschottung"
web=$(compose ps -q web)
knoten() { docker exec "$web" /nodejs/bin/node -e "$1"; }
status() { knoten "fetch('$2', { method: '$1', signal: AbortSignal.timeout(5000) }).then(r => console.log(r.status), () => console.log('weg'))"; }
[ "$(status POST http://llm:11434/api/pull)" = 403 ] || fehler "Ausgang lässt /api/pull durch"
[ "$(status DELETE http://llm:11434/api/delete)" = 403 ] || fehler "Ausgang lässt /api/delete durch"
[ "$(status GET http://llm:11434/api/tags)" = 200 ] || fehler "Ausgang: /api/tags nicht erreichbar"
[ "$(status GET https://github.com)" = weg ] || fehler "Web-App erreicht das Internet (DNS)"
[ "$(status GET http://1.1.1.1)" = weg ] || fehler "Web-App erreicht das Internet (IP)"
# Alles mit Geheimnissen hängt nur im internen Netz; Internet haben nur caddy und die Einmal-Dienste ohne Geheimnisse
for d in db db-rollen auth rest storage functions migrate web worker; do
  netze=$(docker inspect -f '{{range $n, $_ := .NetworkSettings.Networks}}{{$n}} {{end}}' "$(compose ps -aq "$d")")
  [ "$netze" = "${projekt}_intern " ] || fehler "$d hängt in: $netze"
done

schritt "Smoke-Test"
SMOKE_SUPABASE_URL=http://127.0.0.1:54399 SMOKE_SUPABASE_SECRET_KEY="$service_key" \
  SMOKE_FAKE_LLM=1 SMOKE_ERWARTE_WARTET=1 bash scripts/smoke.sh http://everlast.localhost

schritt "Konto anlegen wie in DEPLOY.md und anmelden"
anmelden() {
  printf %s "$passwort" | curl_lokal -sS -o /dev/null -w '%{http_code} %{redirect_url}' \
    --data-urlencode "email=konto@test.local" --data-urlencode "password@-" http://everlast.localhost/auth/login
}
# Auch ein falsches Passwort antwortet mit 303 (auf /login?fehler=1) – erst das Ziel „/“ heißt angemeldet
angemeldet="303 http://everlast.localhost/"
passwort=$(sh deploy/konto-anlegen.sh konto@test.local "$projekt")
[ "$(anmelden)" = "$angemeldet" ] || fehler "Anmeldung mit dem angelegten Konto scheitert"
[ "$(passwort=falsch anmelden)" != "$angemeldet" ] || fehler "Anmeldeprüfung erkennt kein falsches Passwort"

schritt "Neustart wie beim Start der App auf dem NAS: Reihenfolge, Rollen und Migrationen erneut, Daten bleiben"
buendel() { docker run --rm -v "${projekt}_bundle:/b:ro" alpine:3 stat -c %Y /b/register-source.eszip; }
vorher=$(buendel)
compose stop >/dev/null
compose up -d --wait --wait-timeout 300
# Gleicher Stand: nicht neu gebündelt (der Start braucht dann kein npm)
[ "$(buendel)" = "$vorher" ] || fehler "Edge Function beim Neustart neu gebündelt"
for d in db-rollen migrate; do
  [ "$(compose logs "$d" | grep -c 'ok –')" -ge 2 ] || fehler "$d ist beim Neustart nicht erneut gelaufen"
done
curl_lokal -fsS --max-time 5 http://everlast.localhost/api/health | jq -e '.status == "ok"' >/dev/null \
  || fehler "nach dem Neustart nicht gesund"
[ "$(anmelden)" = "$angemeldet" ] || fehler "Konto nach dem Neustart weg"
echo "ok – Live-Aufbau nachgebaut und geprüft"
