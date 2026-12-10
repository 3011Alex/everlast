#!/bin/sh
# Konto für die Live-App anlegen (keine Registrierung). Als root auf dem NAS (TrueNAS-Shell):
#   sh konto-anlegen.sh <email> [compose-projekt]       → gibt das erzeugte Passwort aus
# Die Admin-API ist nur im internen Netz erreichbar; der Aufruf läuft deshalb im Caddy-Container. Schlüssel und
# Passwort gehen per stdin hinein, nicht als Argument von docker exec (sonst in der Prozessliste des NAS). Den
# Schlüssel sieht root auf dem NAS während des wget-Aufrufs trotzdem kurz (BusyBox-wget liest Header nur als
# Argument) – root kann ihn ohnehin aus der App-Konfiguration lesen.
set -eu
email=${1:?E-Mail angeben}
projekt=${2:-ix-everlast}
schluessel=$(docker exec "$projekt-functions-1" printenv SUPABASE_SERVICE_ROLE_KEY)
passwort=$(openssl rand -base64 18)
printf '%s\n{"email": "%s", "password": "%s", "email_confirm": true}\n' "$schluessel" "$email" "$passwort" \
  | docker exec -i "$projekt-caddy-1" sh -ec '
      trap "rm -f /data/konto.json" EXIT
      read -r k; cat >/data/konto.json
      wget -qO- --header "apikey: $k" --header "Authorization: Bearer $k" --header "Content-Type: application/json" \
        --post-file /data/konto.json http://127.0.0.1:8000/auth/v1/admin/users >/dev/null'
echo "$passwort"
