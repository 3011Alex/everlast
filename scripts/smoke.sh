#!/usr/bin/env bash
# Smoke-Test über Caddy gegen eine laufende Farbe: Anmelden → Notebook anlegen → wiederfinden → Abmelden.
# Prüft damit Routing, Session-Cookies hinter dem Proxy, Supabase-Anbindung und RLS mit echtem Nutzer-Token.
#   scripts/smoke.sh http://preview.notebook.localhost
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/release-lib.sh
basis="${1:?Basis-URL angeben, z. B. http://notebook.localhost}"

# Testnutzer über die Admin-API der LOKALEN Supabase (Demo-Schlüssel, nie gegen eine echte Umgebung)
eval "$(bash scripts/supabase-env.sh)"
[[ "$SUPABASE_URL" =~ ^http://(127\.0\.0\.1|localhost): ]] || fehler "smoke.sh arbeitet nur gegen die lokale Supabase"
tmp=$(mktemp -d)
nutzer_id=""
aufraeumen() {
  [ -n "$nutzer_id" ] && { curl -fsS -o /dev/null -X DELETE -H @"$tmp/admin" "$SUPABASE_URL/auth/v1/admin/users/$nutzer_id" || true; }
  rm -rf "$tmp"
}
trap aufraeumen EXIT
(umask 077 && printf 'apikey: %s\nAuthorization: Bearer %s\n' "$SUPABASE_SECRET_KEY" "$SUPABASE_SECRET_KEY" >"$tmp/admin")

email="smoke-$(date +%s)-$RANDOM@test.local"
passwort=$(openssl rand -hex 16)
# Passwort per stdin weiterreichen, nie als Argument (sonst in der Prozessliste sichtbar)
nutzer_id=$(printf %s "$passwort" | jq -Rn --arg e "$email" '{email: $e, password: input, email_confirm: true}' \
  | curl -fsS -H @"$tmp/admin" -H 'Content-Type: application/json' --data-binary @- "$SUPABASE_URL/auth/v1/admin/users" \
  | jq -r .id)

# Ein Request mit Cookie-Jar; gibt „<status> <Weiterleitungsziel>“ aus
anfrage() {
  curl_lokal -sS --max-time 10 -b "$tmp/jar" -c "$tmp/jar" -o "$tmp/body" -w '%{http_code} %{redirect_url}' "$@"
}
erwarte() { [ "$1" = "$2" ] || fehler "Smoke: $3 – erwartet „$2“, erhalten „$1“"; }

erwarte "$(anfrage "$basis/")" "307 $basis/login" "ohne Anmeldung auf /login umgeleitet"
# Passwort über stdin statt als Argument (sonst in der Prozessliste sichtbar)
erwarte "$(printf %s "$passwort" | anfrage --data-urlencode "email=$email" --data-urlencode "password@-" "$basis/auth/login")" \
  "303 $basis/" "Anmeldung"
titel="Smoke $RANDOM"
erwarte "$(anfrage -H 'Origin: http://fremde-seite.example' --data-urlencode "title=$titel" "$basis/notebooks")" \
  "403 " "Formular von fremder Herkunft (CSRF) abgewiesen"
erwarte "$(anfrage --data-urlencode "title=$titel" "$basis/notebooks")" "303 $basis/" "Notebook anlegen"
erwarte "$(anfrage "$basis/")" "200 " "Startseite angemeldet"
grep -q "$titel" "$tmp/body" || fehler "Smoke: angelegtes Notebook nicht auf der Startseite"
grep -q "$email" "$tmp/body" || fehler "Smoke: angemeldeter Nutzer nicht auf der Startseite"
# Session-Refresh: abgelaufene Session → der Proxy erneuert sie und schreibt das neue Cookie zurück
node scripts/session-ablaufen.mjs ablaufen "$tmp/jar"
erwarte "$(anfrage "$basis/")" "200 " "Startseite mit abgelaufener Session"
node scripts/session-ablaufen.mjs pruefen "$tmp/jar" || fehler "Smoke: abgelaufene Session wurde nicht erneuert (Cookie unverändert)"
erwarte "$(anfrage -X POST "$basis/auth/logout")" "303 $basis/login" "Abmelden"
erwarte "$(anfrage "$basis/")" "307 $basis/login" "nach Abmeldung wieder auf /login"
echo "ok – Smoke-Test gegen $basis bestanden"
