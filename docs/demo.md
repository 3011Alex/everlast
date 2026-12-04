# Demo-Ablauf (ca. 20 Minuten)

Ein Weg durch das Projekt für ein Gespräch: erst die App, dann der Betrieb drumherum. Jeder Schritt zeigt etwas,
das im Repo nachprüfbar ist. Vorher einmal komplett durchspielen, die Modelle sind dann geladen.

## Vorbereitung (vor dem Termin)

```bash
make doctor && make db-up && make up    # Stack mit lokalem Modell → http://notebook.localhost:8080
make release QUELLE=ghcr                # signierte Images von main, damit Schritt 3 echt ist
```

Einen Nutzer anlegen: Die App hat bewusst keine Registrierung. Lokal in Supabase Studio
(`http://127.0.0.1:54323` → *Authentication* → *Add user*, „Auto Confirm User“ an).

Im Browser zwei Fenster: Desktop und die Gerätesimulation (Handybreite). Ein kurzes PDF bereitlegen.
GitHub offen: Actions (ein `infra.yml`-Lauf mit Plan in der Zusammenfassung), Security → Code scanning.

## 1. Die App (3 min)

- Anmelden, Notebook anlegen, PDF hochladen. Der Status wechselt von „wartet“ über „wird verarbeitet“ zu „bereit“.
- Frage stellen: Die Antwort kommt als Stream, darunter die Zitate mit Quelle und Seite (`[1] Titel, S. 3`).
- Ein Zitat aufklappen: Auszug des Abschnitts, bei PDFs „Im PDF öffnen (S. x)“.
- „Präsentation“ im Quellen-Panel: entsteht im Hintergrund (Queue, Worker), danach Folien mit Belegen und
  „Als PDF speichern“ ([ADR 0011](adr/0011-praesentation.md)). Mit dem lokalen Modell vorher erstellen, es dauert.
- Dieselbe Seite in Handybreite.
- **Erzählen:** Der Upload geht über eine Edge Function, die Typ und Größe prüft. Ein Worker ohne Supabase-Schlüssel
  verarbeitet ihn über eine Queue (pgmq). Der Parser läuft isoliert ([ADR 0005](adr/0005-ingest.md)).

## 2. Mandantentrennung (2 min)

```bash
make test-db     # pgTAP, RLS mit echten Tokens zweier Nutzer, Parität inkl. Negativtest
```

- **Erzählen:** Die Grenze ist RLS, nicht der App-Code. Getestet werden auch Schreibversuche in fremde Notebooks,
  gefälschte Besitzer, fremde Storage-Pfade. Ein Review fand einen `..`-Pfad-Trick, er ist jetzt Test
  ([ADR 0003](adr/0003-daten-und-mandantentrennung.md)).

## 3. Release, Gates, Rollback (5 min)

```bash
make release QUELLE=ghcr   # Gate Signatur → Migrationen → inaktive Farbe → Health → Smoke → Umschalten
curl --connect-to ::127.0.0.1:8080 -s http://notebook.localhost/api/health   # aktive Farbe
make rollback              # Sekunden, keine Neustarts
```

- In GitHub Actions den letzten `release.yml`-Lauf zeigen: Trivy-Gate, SBOM, Signatur und danach dieselbe Strecke
  mit Last. **0 fehlgeschlagene Requests** beim Umschalten und beim Rollback, genau ein Farbwechsel.
- Gate-Negativtest im selben Log: Eine Farbe mit falschem Supabase-Schlüssel scheitert am Health-Gate und wird nie
  aktiv.
- **Erzählen:** Ein Rollback dreht die Datenbank nicht zurück, deshalb Expand/Contract und Forward-Fix
  ([migration-backout.md](runbooks/migration-backout.md)). Canary ist dokumentiert, aber bewusst nicht gebaut
  ([ADR 0004](adr/0004-blue-green-und-canary.md)).

## 4. Drift (2 min)

```bash
farbe=$(curl --connect-to ::127.0.0.1:8080 -s http://preview.notebook.localhost/api/health | jq -r .color)
docker rm -f "everlast-web-$farbe"                              # die inaktive Farbe, Nutzer merken nichts
bash scripts/tofu.sh plan -detailed-exitcode; echo "Exit $?"   # 2 = Abweichung
make up && bash scripts/tofu.sh plan -detailed-exitcode; echo "Exit $?"   # 0
```

- **Erzählen:** Jedes Release prüft das vorher und bricht ab, statt eine fremde Änderung zu überschreiben
  ([drift.md](runbooks/drift.md)).

## 5. Lieferkette (2 min)

```bash
cosign verify-attestation --type cyclonedx \
  --certificate-identity https://github.com/3011Alex/everlast/.github/workflows/release.yml@refs/heads/main \
  --certificate-oidc-issuer https://token.actions.githubusercontent.com \
  ghcr.io/3011alex/everlast-web:<sha> | jq -r .payload | base64 -d | jq '.predicate.components | length'
```

- **Erzählen:** Actions per SHA gepinnt, Dependabot mit 7 Tagen Wartezeit, zizmor, gitleaks, Trivy. Lokal wird nie
  signiert, sonst stünde eine E-Mail-Adresse im öffentlichen Transparenz-Log
  ([ADR 0002](adr/0002-ci-lieferkette.md)).

## 6. Cloud als Code, nur geplant (4 min)

```bash
bash scripts/cloud-plan.sh prod                # Plan ohne Konto: Netz, Worker-ASG, Vercel, Supabase, DNS
tofu -chdir=infra/modules/aws-org test         # SCPs, OIDC, Trail mit mock_provider
```

- In Actions den `infra.yml`-Lauf zeigen: Plan ohne Konto in der Job-Zusammenfassung, Hardening-Job (frisches
  Ubuntu, `pruefen.sh`).
- **Erzählen:** AWS-Organisation mit SCPs (EU-Regionen, keine Access-Keys, Org nicht verlassen), Organisations-Trail, Identity
  Center, OIDC statt Schlüsseln. Worker ohne SSH, nur SSM, Härtung fail-closed. Warum nur Plan: kein Konto, keine
  Kosten, aber auch keine Behauptung, es liefe ([ADR 0008](adr/0008-cloud-nur-plan.md)). Was erst ein echtes Konto
  zeigt, steht im Runbook [erster-apply.md](runbooks/erster-apply.md).

## 7. Skalierung (2 min)

- Messwerte aus [scaling.md](scaling.md) zeigen: 4 Worker schaffen das 3,5-Fache, solange das Modell mithält. Mit
  dem lokalen CPU-Modell bringen mehr Worker nichts.
- **Erzählen:** Der Engpass ist die Inferenz, nicht die Plattform. Darum zuerst Batchgröße und Modell-Server
  skalieren, Worker nach Queue-Alter. Kubernetes erst ab der Schwelle in [ADR 0001](adr/0001-plattform-ohne-kubernetes.md).

## Ehrlich benennen

- Die Cloud-Module wurden nie angewendet.
- Kein Kontingent je Nutzer, kein OCR, kein Aufräumjob nach Kontolöschung ([security.md](security.md#offen)).
- Mit Claude Code gebaut, jede Etappe als PR mit unabhängigem Review ([README](../README.md#mit-claude-code-gebaut)).
