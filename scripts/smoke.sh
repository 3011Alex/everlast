#!/usr/bin/env bash
# Smoke-Test über Caddy gegen eine laufende Farbe: Anmelden → Notebook anlegen → wiederfinden → Session-Refresh →
# Quelle hochladen → vom Worker verarbeitet → Frage im Chat → Präsentation → löschen (keine Datei-Reste) → Abmelden.
# Prüft damit Routing, Session-Cookies hinter dem Proxy, Supabase-Anbindung, RLS mit echtem Nutzer-Token und den
# Ingest und Chat Ende zu Ende (Edge Function, Queue, Worker, Embedding- und Chat-Modell).
#   scripts/smoke.sh http://preview.notebook.localhost
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/release-lib.sh
basis="${1:?Basis-URL angeben, z. B. http://notebook.localhost}"

# Testnutzer über die Admin-API der LOKALEN Supabase (Demo-Schlüssel, nie gegen eine echte Umgebung). Gegen den
# nachgebauten Live-Aufbau (scripts/live-test.sh) kommen URL und Schlüssel aus SMOKE_SUPABASE_*.
if [ -n "${SMOKE_SUPABASE_URL:-}" ]; then
  SUPABASE_URL=$SMOKE_SUPABASE_URL SUPABASE_SECRET_KEY=${SMOKE_SUPABASE_SECRET_KEY:?}
else
  eval "$(bash scripts/supabase-env.sh)"
fi
# Mit dem Fake-LLM sind Antworten deterministisch – dann auch Inhalte prüfen
fake_llm() { [ "${SMOKE_FAKE_LLM:-}" = 1 ] || grep -q everlast-fake-llm "$LIVE/llm.auto.tfvars.json" 2>/dev/null; }
[[ "$SUPABASE_URL" =~ ^http://(127\.0\.0\.1|localhost): ]] || fehler "smoke.sh arbeitet nur gegen die lokale Supabase"
tmp=$(mktemp -d)
nutzer_id=""
aufraeumen() {
  if [ -n "$nutzer_id" ]; then
    # Erst die Dateien (z. B. wenn der Test nach dem Upload scheitert): Das Löschen des Nutzers erfasst den Storage nicht
    local dateien
    dateien=$(curl -fsS -H @"$tmp/admin" -H 'Content-Type: application/json' -d "{\"prefix\": \"$nutzer_id/\"}" \
      "$SUPABASE_URL/storage/v1/object/list/sources" | jq -c --arg p "$nutzer_id/" '[.[].name | $p + .]' || echo '[]')
    [ "$dateien" = '[]' ] || curl -fsS -o /dev/null -X DELETE -H @"$tmp/admin" -H 'Content-Type: application/json' \
      -d "{\"prefixes\": $dateien}" "$SUPABASE_URL/storage/v1/object/sources" || true
    curl -fsS -o /dev/null -X DELETE -H @"$tmp/admin" "$SUPABASE_URL/auth/v1/admin/users/$nutzer_id" || true
  fi
  rm -rf "$tmp"
}
trap aufraeumen EXIT
(umask 077 && printf 'apikey: %s\nAuthorization: Bearer %s\n' "$SUPABASE_SECRET_KEY" "$SUPABASE_SECRET_KEY" >"$tmp/admin")

# Lokal arbeitet meist ein Worker: Läuft gerade eine Präsentation (bis 15 min, ADR 0011), wartet die Quelle unten
# so lange in der Queue und das Gate liefe ins Zeitlimit. Deshalb vorher warten, bis keine mehr läuft.
for i in $(seq 1 190); do
  laufend=$(docker exec supabase_db_everlast psql -U postgres -qAtc \
    "select count(*) from public.presentations where status in ('pending', 'processing')" 2>/dev/null || echo 0)
  [ "$laufend" = 0 ] && break
  [ "$i" = 1 ] && echo "Smoke: warte, bis laufende Präsentationen fertig sind (Worker belegt, höchstens 15 min) …"
  sleep 5
done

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

# Ingest Ende zu Ende: hochladen (Edge Function prüft und reiht ein) → Worker verarbeitet → bereit → löschen
notebook_id=$(grep -o "href=\"/notebooks/[0-9a-f-]*\">$titel<" "$tmp/body" | grep -o '[0-9a-f-]\{36\}')
kennung="Smoke-Quelle $RANDOM"
printf '%s: Der Leuchtturm von Westerhever steht seit 1908 auf einer Warft.\n' "$kennung" >"$tmp/quelle.txt"
erwarte "$(anfrage -F "datei=@$tmp/quelle.txt;type=text/plain" "$basis/notebooks/$notebook_id/quellen")" \
  "303 $basis/notebooks/$notebook_id" "Quelle hochladen"
for _ in $(seq 1 60); do
  anfrage "$basis/notebooks/$notebook_id" >/dev/null
  grep -q 'data-status="\(ready\|failed\)"' "$tmp/body" && break
  sleep 1
done
grep -q 'data-status="ready"' "$tmp/body" \
  || fehler "Smoke: Quelle nicht verarbeitet ($(grep -o 'data-status="[a-z]*"[^<]*' "$tmp/body" || echo 'keine Quelle'))"
quelle_id=$(grep -o 'action="/quellen/[0-9a-f-]*/loeschen"' "$tmp/body" | grep -o '[0-9a-f-]\{36\}')

# Chat (RAG): Frage → Antwort als Ereignis-Stream → im Verlauf gespeichert. Gegen das Fake-LLM deterministisch
# (es zitiert immer Quelle [1]); ein echtes Modell zitiert nicht verlässlich – dort nur den Ablauf prüfen.
chat() {
  curl_lokal -sS -N --max-time 240 -b "$tmp/jar" -c "$tmp/jar" -o "$tmp/chat" -w '%{http_code}' \
    -H 'Content-Type: application/json' "$@" "$basis/api/chat"
}
frage=$(jq -n --arg n "$notebook_id" '{notebook_id: $n, frage: "Seit wann steht der Leuchtturm von Westerhever?"}')
erwarte "$(curl_lokal -sS -o /dev/null -w '%{http_code}' -H 'Content-Type: application/json' -d "$frage" "$basis/api/chat")" \
  401 "Chat ohne Anmeldung"
erwarte "$(chat -H 'Origin: http://fremde-seite.example' -d "$frage")" 403 "Chat von fremder Herkunft (CSRF)"
erwarte "$(chat -d "$(jq -n --arg n "$(cat /proc/sys/kernel/random/uuid)" '{notebook_id: $n, frage: "x"}')")" 404 \
  "Chat mit unbekanntem Notebook"
# Session läuft in 200 s ab: Der Proxy erneuert erst 90 s vorher, die Chat-Route schon Laufzeit + 1 min vorher
# (mindestens 240 s) – sie muss das Cookie VOR dem Stream erneuern (danach ließe es sich nicht mehr setzen)
node scripts/session-ablaufen.mjs bald "$tmp/jar"
erwarte "$(chat -d "$frage")" 200 "Chat"
node scripts/session-ablaufen.mjs pruefen "$tmp/jar" 300 || fehler "Smoke: Chat hat die bald ablaufende Session nicht erneuert"
grep -q '^event: delta' "$tmp/chat" && grep -q '^event: fertig' "$tmp/chat" \
  || fehler "Smoke: Chat-Antwort unvollständig ($(grep -o '^event: [a-z]*' "$tmp/chat" | sort | uniq -c | tr -s ' \n' ' '))"
if fake_llm; then
  grep -A1 '^event: quellen' "$tmp/chat" | grep -q "\"source_id\":\"$quelle_id\"" || fehler "Smoke: Antwort zitiert die Quelle nicht"
fi
# Fake-LLM mit Verzögerung (scripts/live-test.sh): Vor dem ersten Wort muss der Hinweis „wartet“ gekommen sein
if [ "${SMOKE_ERWARTE_WARTET:-}" = 1 ]; then
  grep -m1 -E '^event: (wartet|delta)' "$tmp/chat" | grep -q wartet || fehler "Smoke: kein Hinweis „wartet“ vor der Antwort"
fi
erwarte "$(anfrage "$basis/notebooks/$notebook_id")" "200 " "Notebook mit Verlauf"
grep -q 'data-rolle="assistant"' "$tmp/body" || fehler "Smoke: Antwort nicht im Verlauf gespeichert"
if fake_llm; then
  grep -q "<blockquote>$kennung:" "$tmp/body" || fehler "Smoke: Zitat ohne Auszug des zitierten Abschnitts"
fi

# Originaldatei hinter dem Zitat-Link: nur die eigene, Text nie als HTML
datei() { curl_lokal -sS --max-time 10 -b "$tmp/jar" -c "$tmp/jar" -o "$tmp/datei" -w '%{http_code} %{content_type}' "$@"; }
erwarte "$(datei "$basis/quellen/$quelle_id/datei")" "200 text/plain; charset=utf-8" "Originaldatei der Quelle"
cmp -s "$tmp/datei" "$tmp/quelle.txt" || fehler "Smoke: Originaldatei weicht von der hochgeladenen ab"
erwarte "$(datei "$basis/quellen/$(cat /proc/sys/kernel/random/uuid)/datei" | cut -d' ' -f1)" 404 \
  "Originaldatei einer unbekannten Quelle"

# Präsentation (Hintergrund: Trigger → Queue → Worker). Fake-LLM: bis „fertig“ samt Folien und Beleg. Ein echtes
# Modell braucht Minuten – dort nur prüfen, dass der Worker sie aufnimmt, und sie während der Arbeit löschen.
praes="$basis/notebooks/$notebook_id/praesentation"
erwarte "$(anfrage -H 'Origin: http://fremde-seite.example' -X POST "$praes/erstellen")" "403 " \
  "Präsentation von fremder Herkunft (CSRF)"
erwarte "$(anfrage -X POST "$praes/erstellen")" "303 $praes" "Präsentation anfordern"
if fake_llm; then
  for _ in $(seq 1 60); do
    anfrage "$praes" >/dev/null
    grep -q 'data-praesentation="\(ready\|failed\)"' "$tmp/body" && break
    sleep 1
  done
  grep -q 'data-praesentation="ready"' "$tmp/body" \
    || fehler "Smoke: Präsentation nicht fertig ($(grep -o 'data-praesentation="[a-z]*"' "$tmp/body" || echo 'keine Seite'))"
  grep -q 'data-folie="3"' "$tmp/body" || fehler "Smoke: Präsentation ohne Folien"
  grep -q "<blockquote>$kennung:" "$tmp/body" || fehler "Smoke: Folie ohne Beleg aus der Quelle"
else
  erwarte "$(anfrage -X POST "$praes/erstellen")" "303 $praes?fehler=laeuft" "zweite Präsentation, während eine läuft"
  for _ in $(seq 1 60); do
    anfrage "$praes" >/dev/null
    grep -q 'data-praesentation="pending"' "$tmp/body" || break
    sleep 1
  done
  ! grep -q 'data-praesentation="pending"' "$tmp/body" || fehler "Smoke: Worker nimmt die Präsentation nicht auf"
fi
erwarte "$(anfrage -X POST "$praes/loeschen")" "303 $basis/notebooks/$notebook_id" "Präsentation löschen"
erwarte "$(anfrage "$praes")" "200 " "Präsentationsseite nach dem Löschen"
grep -q 'data-praesentation="keine"' "$tmp/body" || fehler "Smoke: Präsentation nach dem Löschen noch da"

erwarte "$(anfrage -X POST "$basis/quellen/$quelle_id/loeschen")" "303 $basis/notebooks/$notebook_id?ansicht=quellen" "Quelle löschen"
objekte=$(curl -fsS -H @"$tmp/admin" -H 'Content-Type: application/json' -d "{\"prefix\": \"$nutzer_id/\"}" \
  "$SUPABASE_URL/storage/v1/object/list/sources" | jq length)
[ "$objekte" = 0 ] || fehler "Smoke: Datei nach dem Löschen der Quelle noch im Storage"

# Notebook löschen: mit einer frisch hochgeladenen Quelle (nicht auf den Worker warten) – keine Datei darf bleiben.
# Ob der Worker die Quelle vorher noch verarbeitet oder sie schon gelöscht vorfindet, ist offen; beides ist korrekt.
erwarte "$(anfrage -X POST "$basis/notebooks/$(cat /proc/sys/kernel/random/uuid)/loeschen")" "404 "   "unbekanntes Notebook löschen"
erwarte "$(anfrage -F "datei=@$tmp/quelle.txt;type=text/plain" "$basis/notebooks/$notebook_id/quellen")" \
  "303 $basis/notebooks/$notebook_id" "zweite Quelle hochladen"
erwarte "$(anfrage -H 'Origin: http://fremde-seite.example' -X POST "$basis/notebooks/$notebook_id/loeschen")" \
  "403 " "Notebook löschen von fremder Herkunft (CSRF)"
erwarte "$(anfrage -X POST "$basis/notebooks/$notebook_id/loeschen")" "303 $basis/" "Notebook löschen"
objekte=$(curl -fsS -H @"$tmp/admin" -H 'Content-Type: application/json' -d "{\"prefix\": \"$nutzer_id/\"}" \
  "$SUPABASE_URL/storage/v1/object/list/sources" | jq length)
[ "$objekte" = 0 ] || fehler "Smoke: Dateien nach dem Löschen des Notebooks noch im Storage"
erwarte "$(anfrage "$basis/notebooks/$notebook_id")" "404 " "gelöschtes Notebook"
erwarte "$(anfrage "$basis/")" "200 " "Startseite nach dem Löschen"
! grep -q "$titel" "$tmp/body" || fehler "Smoke: gelöschtes Notebook noch auf der Startseite"
erwarte "$(anfrage -X POST "$basis/auth/logout")" "303 $basis/login" "Abmelden"
erwarte "$(anfrage "$basis/")" "307 $basis/login" "nach Abmeldung wieder auf /login"
echo "ok – Smoke-Test gegen $basis bestanden"
