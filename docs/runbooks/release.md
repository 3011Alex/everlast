# Runbook: Release (lokal, Blue/Green)

**Wann:** Ein neuer Stand von `main` soll live gehen. Für Stände von `main` ist `QUELLE=ghcr` der vorgesehene
Weg: Dann läuft genau das, was `release.yml` geprüft und signiert hat. Ohne `QUELLE` werden die Images lokal
gebaut – für Entwicklung und Pull Requests.

## Ablauf

```bash
git switch main && git pull
make release            # = scripts/release.sh, released immer HEAD (Images lokal gebaut)
make release QUELLE=ghcr  # dieselben Schritte mit den in release.yml signierten Images aus GHCR
```

| Schritt | Was passiert | Scheitert → |
|---|---|---|
| Images | `QUELLE=lokal` (Standard): `everlast-web:<sha>` und `everlast-worker:<sha>` werden gebaut, falls nicht vorhanden. `QUELLE=ghcr`: **Gate Signatur** – Images `<sha>` aus GHCR holen, auf ihren Digest festlegen, SBOM-Attestation von `release.yml` auf `main` für genau diesen Commit prüfen (ADR 0002) | Abbruch bzw. Exit 8 (Signatur), nichts geändert |
| Vorprüfung | Existiert der Stack schon: Plan mit dem aktuellen Stand muss leer sein (kein Drift, kein geänderter Modul-/Caddy-Code, kein abgebrochenes Release), und die Routen-Dateien (`infra/live/local/.runtime/caddy/aktiv`, `preview`) müssen dem Stand entsprechen | Exit 6, nichts geändert → [drift.md](drift.md) |
| Migrationen | `supabase migration up`, danach Passwort der Worker-Rolle setzen (`worker-passwort.sh`) | Abbruch, App unverändert |
| Neue Farbe | Inaktive Farbe bekommt das Image, der Worker das neue Worker-Image (er ist nicht blue/green, ADR 0005); `preview.notebook.localhost` zeigt darauf. Vorher prüft das Skript am Plan, dass die aktive Farbe, ihre Route, Caddy und das Netz unverändert bleiben | Exit 6, nichts angewendet, Stand zurückgeschrieben |
| Gate 1: Health | `tofu apply` wartet auf „healthy“ (Supabase erreichbar, Schlüssel gültig) | Exit 3, vorheriger Stand wiederhergestellt¹ |
| Gate 2: Smoke | `scripts/smoke.sh` gegen die Preview: Login, CSRF-Abweisung, Notebook anlegen, wiederfinden, Session-Refresh nach Ablauf, Quelle hochladen → vom Worker verarbeitet (`ready`) → Frage im Chat (Antwort-Stream, gespeichert; mit Fake-LLM auch das Zitat) → Quelle und Notebook löschen ohne Datei-Reste, Logout. Vorher lädt `llm-bereit.sh` fehlende Modelle | Exit 4, vorheriger Stand wiederhergestellt¹ |
| Umschalten | `notebook.localhost` → neue Farbe (Routen-Datei atomar ersetzt, kein Caddy-Reload; laufende Requests laufen zu Ende); danach muss `notebook.localhost` die neue Farbe melden | Exit 5, alte Farbe bleibt bzw. wird wieder aktiv¹ |

¹ Auch die Wiederherstellung läuft über die Plan-Prüfung. Lehnt sie den Plan ab, meldet das Skript eine WARNUNG:
Stand ist zurückgeschrieben, aber nicht angewendet → `make up` bzw. [drift.md](drift.md).

Danach läuft die alte Farbe weiter unter `preview.notebook.localhost:8080` – sie ist das Rollback-Ziel
([rollback.md](rollback.md)).

## Prüfen

```bash
curl --connect-to ::127.0.0.1:8080 -s http://notebook.localhost/api/health   # {"status":"ok","color":…,"version":<sha>}
```

Im Browser (http://notebook.localhost:8080) zeigt die Fußzeile Version und Farbe.

## Signierte Images (QUELLE=ghcr)

`release.yml` läuft bei jedem Push auf `main`: bauen → Trivy-Gate und SBOM → signieren → Release Ende zu Ende mit
genau diesen Images (Status unter *Actions → release*). Lokal danach:

```bash
make release QUELLE=ghcr   # Exit 8: Image fehlt oder Signatur passt nicht – nichts geändert
```

Von Hand prüfen (dasselbe wie das Gate):

```bash
cosign verify-attestation --type cyclonedx \
  --certificate-identity https://github.com/3011Alex/everlast/.github/workflows/release.yml@refs/heads/main \
  --certificate-oidc-issuer https://token.actions.githubusercontent.com \
  --certificate-github-workflow-sha "$(git rev-parse HEAD)" \
  ghcr.io/3011alex/everlast-web@sha256:…   # Digest: docker image inspect -f '{{.RepoDigests}}' …
# SBOM lesen: dieselbe Zeile | jq -r .payload | base64 -d | jq '.predicate.components | length'
```

- **Exit 8 „nicht abrufbar“:** `release.yml` für diesen Commit noch nicht durch (oder gescheitert), oder die
  GHCR-Pakete sind privat. Die Pakete dieses Repos sind öffentlich; in einem Fork sind neue Pakete zunächst privat.
  Dann einmalig unter *Package settings → Change visibility* auf öffentlich stellen oder `docker login ghcr.io` mit
  einem Token mit `read:packages`.
- **Exit 8 „nicht signiert“:** Das Image stammt nicht aus `release.yml` auf `main` oder nicht aus diesem Commit.
  Nicht übergehen – herausfinden, woher das Image kommt.
- **Trivy-Gate rot in `release.yml`:** Eine neue Lücke mit verfügbarem Fix im Image. Basis-Image bzw. Abhängigkeit
  aktualisieren (neuer PR). Nur wenn die Lücke nachweislich nicht ausnutzbar ist: Eintrag mit Begründung und
  Ablaufdatum in `.trivyignore`.
- Ältere Commits ohne `release.yml`-Lauf lassen sich nur lokal gebaut releasen (`QUELLE=lokal`). Dasselbe gilt,
  wenn `release.yml` für einen Commit gescheitert ist – dann gibt es für ihn keine signierten Images.
- `make rollback` prüft keine Signatur: Es schaltet auf die Farbe zurück, die schon durch ein Release (mit dessen
  Gates) kam. Wurde sie lokal gebaut released, läuft nach dem Rollback ein unsigniertes Image.

## Migrationen: Expand/Contract

Ein Rollback dreht die Datenbank **nicht** zurück, und während des Releases laufen alte und neue Version gleichzeitig
gegen dasselbe Schema. Deshalb:

1. **Expand** (Release N): nur hinzufügen – neue Spalten nullable oder mit Default, neue Tabellen, neue Funktionen.
2. Code auf das neue Schema umstellen (Release N+1).
3. **Contract** (frühestens Release N+2, nach dem Rollback-Fenster): Altes entfernen.

Fehlerhafte Migration? Nie zurückdrehen, sondern **Forward-Fix**: neue Migration, die den Fehler behebt.
Bestehende Migrationen ändern ist verboten (CI-Check `migrations-append-only.sh`).

## Fallstricke

- Gate 2 braucht das Sprachmodell. Standard ist der Ollama-Container (`infra/live/local/llm-standard.json`);
  das erste Release lädt die Modelle (~4 GB). Ohne Modell: `make fake-llm` (Test-Double, schreibt
  `infra/live/local/llm.auto.tfvars.json`); eigener Server: dort `llm_base_url`/`chat_model` eintragen.
- Chat-Modell wechseln (`chat_model` in `llm.auto.tfvars.json`): `make release` – das neue Modell läuft erst in
  der neuen Farbe, Gate 2 prüft es, `make rollback` stellt das alte wieder her. Embedding-Modell und Server
  (`embed_model`, `llm_base_url`) gelten dagegen für Worker und beide Farben gleich: `make up && make release`
  (`make up` ersetzt beide Farben auf einmal, kurze Unterbrechung; die `make release`-Vorprüfung lehnt die
  Änderung vorher ab). Das Release ist nötig, weil die Chat-URL (`LLM_BASE_URL`) in der Farb-Umgebung steht und
  sonst noch auf den alten Server zeigt. Ein neues Embedding-Modell heißt zudem: alle Quellen neu einbetten
  (ADR 0005).
- Präsentationen erzeugt der Worker (ADR 0011): Er nimmt `chat_model` aus dem Stack, nicht aus der Farbe. Ein
  Modellwechsel ändert damit auch den Worker – wie beim Embedding-Modell `make up && make release`; ein Rollback
  der App stellt das Präsentationsmodell nicht zurück.
- Sentry-DSN setzen oder ändern (`infra/live/local/sentry.auto.tfvars.json`, ADR 0007): `make up && make release`.
  `make up` startet nur den Worker neu (die Vorprüfung des Releases lehnt die offene Änderung sonst ab), das
  Release bringt die DSN in die neue Farbe – durch Gate 2, mit Rollback.
- Ollama-Image (wie Caddy per Digest gepinnt, `ollama_image` in `infra/modules/local-stack/variables.tf`) und die
  erwarteten Modell-IDs (`llm-standard.json`) aktualisiert Dependabot nicht – bewusst von Hand.
- Fehlt die Edge Runtime der lokalen Supabase, scheitern Upload und Smoke-Test mit 503, und `/api/health` meldet
  503 (Gate 1 greift). Häufigste Ursache: ein Neustart von Docker (z. B. wenn WSL die Distribution im Leerlauf
  beendet) – die CLI legt ihren Container ohne Restart-Policy an. Nur `make db-up` setzt die Policy nach und startet
  ihn; nach einem direkten `supabase start` fehlt sie wieder.
- Upload scheitert ebenso (Log der Edge Runtime: „failed to determine entrypoint“) nach einem
  Branch-Wechsel, der `supabase/functions` neu anlegt: Der Bind-Mount zeigt noch auf das alte Verzeichnis.
  Abhilfe: `docker restart supabase_edge_runtime_everlast`.

- Nur committete Stände werden released (sauberer Working Tree).
- Sessions sind pro Host getrennt (Cookies ohne Domain): Wer auf der Preview angemeldet ist, ist es nicht auf
  `notebook.localhost`. Beim Umschalten bleiben Nutzer angemeldet – die Session liegt im Cookie, nicht in der Farbe.
- Ein geöffneter Browser kann nach dem Umschalten alte JS-Chunks anfragen, die die neue Version nicht mehr hat
  („Version Skew“, siehe ADR 0004). Neu laden hilft.
- Caddy lauscht fest auf `127.0.0.1:8080` (Port 80 ist unter Windows oft belegt, z. B. durch IIS).
- Änderungen am Stack-Code selbst (Modul, Caddy-Vorlage, Caddy-Image, Container-Einstellungen wie Speicherlimit)
  lehnt `make release` an der Vorprüfung ab: Sie träfen sonst ungeprüft die aktive Farbe bzw. Route. Bewusst per
  `make up` anwenden – Achtung: Betrifft die Änderung den Web-Container, ersetzt `make up` beide Farben zugleich
  (kurze Unterbrechung).
- Das Caddy-Image ist in `infra/modules/local-stack/variables.tf` per Digest gepinnt; Dependabot aktualisiert es
  nicht. Neuen Digest: `docker buildx imagetools inspect caddy:<version>-alpine`.
