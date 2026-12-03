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
- **Abgebrochenes Release** (Ctrl-C mitten im Umschalten): `release.auto.tfvars.json` beschreibt dann nicht mehr,
  was läuft. Welche Farbe tatsächlich aktiv ist, zeigt
  `curl --connect-to ::127.0.0.1:8080 -s http://notebook.localhost/api/health`; `active_color`/`preview_color` in
  der Datei entsprechend korrigieren, bis der Plan leer ist – **nicht** einfach `make up`, das würde ohne Gates
  umschalten.

## Nicht erkannt

- Änderungen an Caddy zur Laufzeit über die Admin-API (nur im Container erreichbar). Der Health-Check über
  `notebook.localhost` zeigt aber, ob die richtige Farbe antwortet.
- Datenbank-Drift: dafür gibt es `scripts/db-parity.sh` (siehe ADR 0003).

## State-Passphrase verloren

Der State ist verschlüsselt (`infra/live/local/.runtime/state-passphrase`). Ohne Passphrase ist er unlesbar.
Lokal ist das unkritisch, alles lässt sich neu aufbauen:

```bash
docker rm -f everlast-web-blue everlast-web-green everlast-caddy; docker network rm everlast
rm -f infra/live/local/terraform.tfstate* infra/live/local/release.auto.tfvars.json
make up
```
