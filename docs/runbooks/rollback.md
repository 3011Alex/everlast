# Runbook: Rollback

**Wann:** Nach einem Release verhält sich die neue Version falsch (Fehler, Monitoring, Nutzerberichte).

## Ablauf

```bash
make rollback           # = scripts/rollback.sh
```

- Schaltet `notebook.localhost` auf die vorherige Farbe zurück – sie läuft seit dem Release unverändert als Preview.
- Nur wenn diese Farbe „healthy“ ist und der Stack dem Release-Stand entspricht (Plan leer, Routen-Dateien wie im
  Stand, siehe [drift.md](drift.md)); sonst Abbruch ohne Änderung.
- Dauer: Sekunden (nur die Routen-Datei wird ersetzt, kein Neustart der App, kein Caddy-Reload); laufende
  Requests werden zu Ende bedient.
- Die fehlerhafte Version bleibt als Preview erreichbar – zum Untersuchen.
- **Danach** wird der Worker (nicht blue/green) auf das Image gesetzt, mit dem die Ziel-Farbe released wurde.
  Nachrichten in Arbeit gibt er beim Beenden frei; sie werden danach erneut verarbeitet.
- Exit 7: Die App ist zurückgerollt, nur der Worker nicht (z. B. Image nach `docker image prune` weg). Ist der
  Worker selbst das Problem: Image auf dem alten Commit neu bauen
  (`docker build -f apps/worker/Dockerfile -t everlast-worker:<sha> .`), `worker_image` in
  `infra/live/local/release.auto.tfvars.json` darauf setzen, `make up`.
- Antwortet danach nicht die Ziel-Farbe, nimmt das Skript den Rollback selbst zurück (Exit 1).

## Cloud (Vercel)

Vorbereitet, nie geübt. Das vorherige Produktiv-Deployment bleibt bei Vercel erhalten. Angemeldet über
`VERCEL_TOKEN` (oder `vercel login`), im Projektordner nach `vercel link` bzw. mit `--scope <team>`:

```bash
vercel rollback --yes              # zurück auf das vorherige Produktiv-Deployment (Instant Rollback)
vercel promote <deployment-url>    # oder gezielt ein älteres Deployment befördern
```

- Dauer: Sekunden, kein Neubau. Datenbank und Edge Function bleiben wie bei lokal (siehe unten).
- Danach wieder über `deploy.yml` deployen; Vercel befördert nach einem Rollback nicht automatisch.

## Was ein Rollback NICHT tut

- **Datenbank:** Migrationen bleiben angewendet. Weil Releases Expand/Contract folgen ([release.md](release.md)),
  läuft die alte Version mit dem neuen Schema. Ist eine Migration selbst das Problem: Forward-Fix.
- **Daten:** Was die neue Version geschrieben hat, bleibt.
- **Präsentationen (ADR 0011):** Geht der Rollback hinter das Release mit Präsentationen zurück, liest der alte
  Worker die Queue `praesentation` nicht und die alte App zeigt sie nicht. Angeforderte Präsentationen bleiben
  liegen, bis wieder ein neuer Worker läuft; der erstellt sie dann (oder archiviert die Nachricht, wenn die Zeile
  inzwischen gelöscht ist).

## Prüfen

```bash
curl --connect-to ::127.0.0.1:8080 -s http://notebook.localhost/api/health   # color = vorherige Farbe
make smoke
```

## Danach

- Ursache beheben, neues Release (`make release`) – es landet wieder in der inaktiven Farbe.
- Kein Rollback-Ziel (es lief nur eine Farbe)? Letzten guten Commit auschecken und `make release`.
