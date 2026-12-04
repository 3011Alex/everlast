# Runbook: Release (lokal, Blue/Green)

**Wann:** Ein neuer Stand von `main` soll live gehen.

## Ablauf

```bash
git switch main && git pull
make release            # = scripts/release.sh, released immer HEAD
```

| Schritt | Was passiert | Scheitert → |
|---|---|---|
| Images | `everlast-web:<sha>` und `everlast-worker:<sha>` werden gebaut, falls nicht vorhanden (ab Etappe 5: signierte Images aus GHCR, `cosign verify`) | Abbruch, nichts geändert |
| Vorprüfung | Existiert der Stack schon: Plan mit dem aktuellen Stand muss leer sein (kein Drift, kein geänderter Modul-/Caddy-Code, kein abgebrochenes Release), und die Routen-Dateien (`infra/live/local/.runtime/caddy/aktiv`, `preview`) müssen dem Stand entsprechen | Exit 6, nichts geändert → [drift.md](drift.md) |
| Migrationen | `supabase migration up`, danach Passwort der Worker-Rolle setzen (`worker-passwort.sh`) | Abbruch, App unverändert |
| Neue Farbe | Inaktive Farbe bekommt das Image, der Worker das neue Worker-Image (er ist nicht blue/green, ADR 0005); `preview.notebook.localhost` zeigt darauf. Vorher prüft das Skript am Plan, dass die aktive Farbe, ihre Route, Caddy und das Netz unverändert bleiben | Exit 6, nichts angewendet, Stand zurückgeschrieben |
| Gate 1: Health | `tofu apply` wartet auf „healthy“ (Supabase erreichbar, Schlüssel gültig) | Exit 3, vorheriger Stand wiederhergestellt¹ |
| Gate 2: Smoke | `scripts/smoke.sh` gegen die Preview: Login, CSRF-Abweisung, Notebook anlegen, wiederfinden, Session-Refresh nach Ablauf, Quelle hochladen → vom Worker verarbeitet (`ready`) → löschen ohne Datei-Reste, Logout | Exit 4, vorheriger Stand wiederhergestellt¹ |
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

## Migrationen: Expand/Contract

Ein Rollback dreht die Datenbank **nicht** zurück, und während des Releases laufen alte und neue Version gleichzeitig
gegen dasselbe Schema. Deshalb:

1. **Expand** (Release N): nur hinzufügen – neue Spalten nullable oder mit Default, neue Tabellen, neue Funktionen.
2. Code auf das neue Schema umstellen (Release N+1).
3. **Contract** (frühestens Release N+2, nach dem Rollback-Fenster): Altes entfernen.

Fehlerhafte Migration? Nie zurückdrehen, sondern **Forward-Fix**: neue Migration, die den Fehler behebt.
Bestehende Migrationen ändern ist verboten (CI-Check `migrations-append-only.sh`).

## Fallstricke

- Gate 2 braucht ein Embedding-Modell. Bis Etappe 4c (Ollama-Container) vorher `make fake-llm` ausführen
  (Test-Double, schreibt `infra/live/local/llm.auto.tfvars.json`) oder dort einen eigenen Ollama-Server eintragen.
- Nach einem Neustart von Docker (z. B. wenn WSL die Distribution im Leerlauf beendet) fehlt die Edge Runtime der
  lokalen Supabase – ihr Container hat keine Restart-Policy. Symptom: Upload und Smoke-Test scheitern mit 503.
  Abhilfe: `pnpm exec supabase stop && make db-up`, danach `make up`.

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
