# Live-Deployment auf TrueNAS

Everlast läuft live als TrueNAS Custom App unter **https://everlast.auresmedia.de**: Supabase self-hosted, Web-App und
Worker aus GHCR, Sprachmodell über die Warteschlange („Ampel“) vor dem Ollama des NAS. Aufbau und Abschottung stehen
im Kopf von [`docker-compose.truenas.yml`](docker-compose.truenas.yml); warum so, steht in der README unter
„Live-Demo“.

Nachweis ohne NAS: `make live-test` baut genau diese Compose-Datei mit frischen Test-Schlüsseln und Fake-LLM nach und
fährt den Smoke-Test dagegen (läuft auch in CI, Job „Live-Aufbau“).

## Erstinstallation

1. **Commit wählen:** ein Commit auf `main`, für den `release.yml` grün ist (Images
   `ghcr.io/3011alex/everlast-{web,worker}:<sha>` sind öffentlich, kein `docker login` nötig).
2. **Schlüssel erzeugen** (lokal): `bash deploy/schluessel.sh` – Ausgabe in den Passwort-Manager, nirgends ins Repo.
3. **App anlegen:** TrueNAS → Apps → Discover Apps → Custom App → Install via YAML, Name `everlast`, Inhalt der
   Compose-Datei einfügen und ersetzen:
   - `PASTE_COMMIT` (alle Stellen) → voller Commit-Hash aus Schritt 1
   - `PASTE_LLM_ZIEL` → `http://<NAS-IP>:11400` (Ampel; die Adresse steht nie im Repo)
   - alle übrigen `PASTE_*` → Werte aus Schritt 2
4. **Start prüfen:** `konfig`, `db-rollen` und `migrate` enden mit „ok“ bzw. Exit 0, danach werden `web` und `worker`
   gesund. Von einem Rechner im LAN: `curl http://<NAS-IP>:3015/api/health` → `{"status":"ok", …}`.
5. **Konten anlegen** (keine Registrierung). Die Admin-API ist nur im internen Netz erreichbar; als root auf dem NAS
   (TrueNAS-Shell) [`konto-anlegen.sh`](konto-anlegen.sh) ausführen – es gibt das erzeugte Passwort aus
   (`make live-test` benutzt dasselbe Skript):
   ```sh
   sh konto-anlegen.sh demo@example.org
   ```
6. **Cloudflare** (Zero Trust → Networks → Tunnels → AuresMedia-Tunnel → Public Hostnames → Add):
   `everlast.auresmedia.de` → HTTP → `http://<NAS-IP>:3015`, **ohne** „HTTP Host Header“ (die App vergleicht Host und
   Origin, sonst 403). Dazu eine Rate-Limiting-Regel auf `/auth/login` (10 Anfragen je Minute und IP → Block: alle
   Anmeldungen kommen bei Auth von derselben Container-Adresse an, dessen eigene Grenze greift also nicht je Nutzer),
   „Always Use HTTPS“ und HSTS.
7. **Abnahme:** von außen (Handy im Mobilfunk) anmelden, PDF hochladen, Frage mit Zitat und PDF-Link, Präsentation –
   am Desktop und auf Handybreite.

## Update

Neuer Commit (Schritt 1) → in der App alle Vorkommen des alten Hashes ersetzen →
`midclt call -j app.update everlast '{"custom_compose_config_string": "…"}'` oder über die Oberfläche speichern.
`konfig` lädt die Konfiguration des neuen Commits, `functions-bundle` bündelt die Edge Function neu, `migrate` spielt
neue Migrationen ein, erst dann starten `web` und `worker` neu. `caddy` und `functions` tragen den Commit ebenfalls
(`KONFIG_COMMIT`) und werden deshalb mit neu angelegt. Migrationen sind nur additiv ([migration-backout.md](../docs/runbooks/migration-backout.md)); zurück
heißt: alten Hash wieder eintragen.

## Prüfen

- Aus dem LAN ist nur Port 3015 offen: `nmap -p- <NAS-IP>` zeigt für die App nichts außer 3015.
- `make live-test` prüft lokal: Der Ausgang zum Sprachmodell lehnt alles außer `/api/chat`, `/api/embed`,
  `/api/tags`, `/api/version` ab (403); die Web-App erreicht kein Internet (weder per Name noch per IP); alle Dienste
  mit Geheimnissen hängen nur im internen Netz; nach Stoppen und Starten laufen Rollen und Migrationen erneut, das
  angelegte Konto meldet sich weiter an.
- Auf dem NAS zusätzlich (nicht im Test nachgebaut): NAS-Neustart → `/api/health` wieder `ok`; `konfig` lädt bei
  gleichem Commit nichts neu, GitHub muss dafür nicht erreichbar sein. Ob „Install via YAML“ Anker (`x-haertung`)
  übernimmt, beim ersten Anlegen prüfen.
- Ampel weg: Die App bleibt erreichbar, der Chat meldet „Antwort nicht möglich“ statt zu hängen.

## Grenzen

- Ein Worker arbeitet nacheinander: Wartet eine Präsentation beim GPU-Server (bis 30 min, `PRAES_ZEITLIMIT_MIN`),
  warten neue Uploads so lange. Im Chat laufen höchstens zwei Fragen gleichzeitig; eine dritte bekommt „Ausgelastet“.
  Für eine Demo mit wenigen Prüfern reicht das; mehr Worker helfen erst mit mehr GPU (docs/scaling.md).
- Alle Anmeldungen erreichen Auth über den Web-Container, also mit derselben Adresse: Dessen eigenes Rate-Limit gilt
  für alle zusammen. Die Grenze je Besucher-IP setzt die Cloudflare-Regel aus Schritt 6.
- Ein Datenbank-Passwort für `supabase_admin` und die Dienstrollen (wie im offiziellen Self-Hosting). Es lässt sich
  nach der ersten Installation nicht einfach ändern (die Datenbank übernimmt es nur beim ersten Start).

## Bewusst nicht

Kein Blue/Green live (lokal und in CI belegt), kein Watchtower (Migrationen und Images sollen gemeinsam wechseln),
keine Registrierung und kein Mailversand, keine Backups, kein Sentry (die App hat live keinen Weg ins Internet),
keine Signaturprüfung auf dem NAS (die Images prüft `release.yml`; lokal ist die Prüfung ein Release-Gate).
