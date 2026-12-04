# Runbook: Drift

**Drift** heißt: Die laufende Umgebung weicht von dem ab, was OpenTofu beschreibt – z. B. ein Container wurde von
Hand gelöscht, gestoppt oder mit anderen Werten neu gestartet.

## Erkennen

```bash
bash scripts/tofu.sh plan -detailed-exitcode   # 0 = keine Abweichung, 2 = Abweichung, 1 = Fehler
```

In CI (`make e2e`) wird nach jedem Schritt geprüft, dass der Plan leer ist, und ein Drift-Fall durchgespielt:
Container von Hand gelöscht → Plan erkennt genau diesen einen → `apply` legt ihn neu an → Plan wieder leer.

## Beheben

1. Plan lesen: Was genau weicht ab? Nur das Erwartete?
2. War die Änderung gewollt (Hotfix von Hand)? Dann **erst ins Repo** übernehmen (PR), danach anwenden –
   sonst dreht `apply` den Hotfix zurück.
3. Sonst: `bash scripts/tofu.sh apply` stellt den beschriebenen Zustand wieder her. Die aktive Farbe ist davon nur
   betroffen, wenn sie selbst abweicht.

## Release oder Rollback bricht an der Vorprüfung ab (Exit 6)

Sobald der Stack existiert, verlangen `make release` und `make rollback`, dass der Plan mit dem aktuellen
Release-Stand leer ist. Ursachen:

- **Drift** (siehe oben) → beheben, dann erneut.
- **Geänderter Stack-Code** (Modul, Caddy-Vorlage) → Plan lesen und bewusst `make up`.
- **Routen-Datei weicht ab** („Route „aktiv“ zeigt auf …“): `infra/live/local/.runtime/caddy/aktiv` bzw.
  `preview` wurde von Hand geändert oder gelöscht, oder ein Apply brach mitten im Umschalten ab. Den Plan sieht
  das nicht. Welche Farbe tatsächlich antwortet, zeigt der Health-Aufruf unten. Wieder auf den Stand bringen:
  `bash scripts/tofu.sh apply -replace='module.stack.terraform_data.route["aktiv"]'` (bzw. `["preview"]`).
  Soll die andere Farbe aktiv sein, ist das ein Rollback: `make rollback`, nicht die Datei von Hand ändern.
  `make up` repariert die Dateien nicht (der Plan ist ja leer). Brach ein Apply mitten im Umschalten hart ab
  (SIGKILL), kann die Datei schon umgeschaltet sein, der State aber nicht: Stand auf den State-Stand bringen
  (Plan leer) und dann wie oben `-replace` – das schaltet den Verkehr auf die Farbe laut Stand. Die Farbe laut
  State (er ist verschlüsselt) zeigt `bash scripts/tofu.sh state show 'module.stack.terraform_data.route["aktiv"]'`
  unter `triggers_replace`.
- **Abgebrochenes Release** (Ctrl-C mitten im Umschalten): `release.auto.tfvars.json` beschreibt dann nicht mehr,
  was läuft. Welche Farbe tatsächlich aktiv ist, zeigt
  `curl --connect-to ::127.0.0.1:8080 -s http://notebook.localhost/api/health`; `active_color`/`preview_color` in
  der Datei entsprechend korrigieren, bis der Plan leer ist – **nicht** einfach `make up`, das würde ohne Gates
  umschalten.

## Nicht erkannt

- Änderungen an Caddy zur Laufzeit über die Admin-API (nur im Container erreichbar). Der Health-Check über
  `notebook.localhost` zeigt aber, ob die richtige Farbe antwortet.
- Geänderte Routen-Dateien erkennt nicht `tofu plan`, sondern die Vorprüfung von `make release`/`make rollback`
  (siehe oben).
- Datenbank-Drift: dafür gibt es `scripts/db-parity.sh` (siehe ADR 0003).

## State-Passphrase verloren

Der State ist verschlüsselt (`infra/live/local/.runtime/state-passphrase`). Ohne Passphrase ist er unlesbar.
Lokal ist das unkritisch, alles lässt sich neu aufbauen:

```bash
docker rm -f $(docker ps -aq --filter 'name=^everlast-')   # App, Caddy, Worker, Ollama (Modelle bleiben im Volume)
docker network rm everlast everlast-llm
rm -f infra/live/local/terraform.tfstate* infra/live/local/release.auto.tfvars.json
make up
```
