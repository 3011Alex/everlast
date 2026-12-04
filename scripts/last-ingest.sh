#!/usr/bin/env bash
# Massen-Ingestion messen (docs/scaling.md): N Quellen über die App hochladen und die Zeit messen, bis alle
# verarbeitet sind. Nur gegen den lokalen Stack. Ablauf (Modell, Worker-Zahl, Rückweg): docs/scaling.md
#   bash scripts/tofu.sh apply -var worker_count=4
#   scripts/last-ingest.sh 40
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/release-lib.sh
anzahl="${1:-40}"
[[ "$anzahl" =~ ^[1-9][0-9]{0,2}$ ]] || fehler "Anzahl Quellen: 1 bis 999"
basis=http://notebook.localhost

# Testnutzer über die Admin-API der LOKALEN Supabase (Demo-Schlüssel, nie gegen eine echte Umgebung)
eval "$(bash scripts/supabase-env.sh)"
[[ "$SUPABASE_URL" =~ ^http://(127\.0\.0\.1|localhost):[0-9]+/?$ ]] || fehler "last-ingest.sh arbeitet nur gegen die lokale Supabase"
tmp=$(mktemp -d)
nutzer_id=""
aufraeumen() {
  if [ -n "$nutzer_id" ]; then
    # Erst die Dateien: Das Löschen des Nutzers erfasst den Storage nicht
    local dateien
    dateien=$(curl -fsS -H @"$tmp/admin" -H 'Content-Type: application/json' -d "{\"prefix\": \"$nutzer_id/\", \"limit\": 1000}" \
      "$SUPABASE_URL/storage/v1/object/list/sources" | jq -c --arg p "$nutzer_id/" '[.[].name | $p + .]' || echo '[]')
    [ "$dateien" = '[]' ] || curl -fsS -o /dev/null -X DELETE -H @"$tmp/admin" -H 'Content-Type: application/json' \
      -d "{\"prefixes\": $dateien}" "$SUPABASE_URL/storage/v1/object/sources" || true
    curl -fsS -o /dev/null -X DELETE -H @"$tmp/admin" "$SUPABASE_URL/auth/v1/admin/users/$nutzer_id" || true
  fi
  rm -rf "$tmp"
}
trap aufraeumen EXIT
(umask 077 && printf 'apikey: %s\nAuthorization: Bearer %s\n' "$SUPABASE_SECRET_KEY" "$SUPABASE_SECRET_KEY" >"$tmp/admin")

email="last-$(date +%s)-$RANDOM@test.local"
passwort=$(openssl rand -hex 16)
nutzer_id=$(printf %s "$passwort" | jq -Rn --arg e "$email" '{email: $e, password: input, email_confirm: true}' \
  | curl -fsS -H @"$tmp/admin" -H 'Content-Type: application/json' --data-binary @- "$SUPABASE_URL/auth/v1/admin/users" \
  | jq -er .id)

anfrage() {
  curl_lokal -sS --max-time 30 -b "$tmp/jar" -c "$tmp/jar" -o "$tmp/body" -w '%{http_code}' "$@"
}
[ "$(printf %s "$passwort" | anfrage --data-urlencode "email=$email" --data-urlencode "password@-" "$basis/auth/login")" = 303 ] \
  || fehler "Anmeldung gescheitert"
titel="Last $RANDOM"
[ "$(anfrage --data-urlencode "title=$titel" "$basis/notebooks")" = 303 ] || fehler "Notebook anlegen gescheitert"
anfrage "$basis/" >/dev/null
notebook_id=$(grep -o "href=\"/notebooks/[0-9a-f-]*\">$titel<" "$tmp/body" | grep -o '[0-9a-f-]\{36\}') \
  || fehler "Notebook nicht gefunden"

# Je Quelle 20 Absätze mit zufälligen Wörtern (~19 KB, gut 20 Abschnitte à 1000 Zeichen)
for i in $(seq "$anzahl"); do
  for a in $(seq 20); do
    printf 'Quelle %s, Absatz %s: %s\n' "$i" "$a" "$(head -c 660 /dev/urandom | base64 -w0 | tr -d '+/=' | sed 's/.\{9\}/& /g')"
  done >"$tmp/q$i.txt"
done

worker=$(docker ps -q --filter 'name=^everlast-worker-' | wc -l)
start=$(date +%s.%N)
for i in $(seq "$anzahl"); do
  [ "$(anfrage -F "datei=@$tmp/q$i.txt;type=text/plain" "$basis/notebooks/$notebook_id/quellen")" = 303 ] \
    || fehler "Upload $i gescheitert ($(head -c 200 "$tmp/body"))"
done
hochgeladen=$(date +%s.%N)

frist=$(($(date +%s) + 1800))
while :; do
  anfrage "$basis/notebooks/$notebook_id" >/dev/null
  fertig=$({ grep -o 'data-status="\(ready\|failed\)"' "$tmp/body" || true; } | wc -l)
  [ "$fertig" -ge "$anzahl" ] && break
  [ "$(date +%s)" -lt "$frist" ] || fehler "nach 30 Minuten erst $fertig von $anzahl Quellen verarbeitet"
  sleep 1
done
ende=$(date +%s.%N)
fehlgeschlagen=$({ grep -o 'data-status="failed"' "$tmp/body" || true; } | wc -l)
[ "$fehlgeschlagen" = 0 ] || fehler "$fehlgeschlagen Quellen fehlgeschlagen"

awk -v w="$worker" -v n="$anzahl" -v s="$start" -v h="$hochgeladen" -v e="$ende" 'BEGIN {
  printf "Worker: %d, Quellen: %d, Upload: %.1f s, gesamt bis alle bereit: %.1f s, Durchsatz: %.1f Quellen/min\n",
    w, n, h - s, e - s, n / ((e - s) / 60)
}'
