# everlast – NotebookLM-Klon als Infrastruktur-Showcase

Quellen (PDF, Text) hochladen und mit ihnen chatten – Antworten mit Quellenangaben, die sich bis zur PDF-Seite
nachprüfen lassen. Aus den Quellen entsteht auf Wunsch eine Präsentation mit Belegen je Folie. Die App ist bewusst klein;
der Schwerpunkt liegt auf der Infrastruktur drumherum.

> **Status: alle Etappen umgesetzt** ([Roadmap](#roadmap)); die Cloud-Module werden nur geplant und getestet.
> Nichts in dieser README behauptet einen Stand, der nicht im Repo nachprüfbar ist.

## Ziele

- **Infrastructure as Code mit OpenTofu** – der lokale Stack wird angewendet; Cloud-Module (AWS-Organisation,
  Worker, Cloudflare, Vercel, Supabase) werden nur per `tofu test` und Plan geprüft, nie angewendet
- **Sicherheit** – RLS mit echten Nutzer-Tokens getestet, Trivy, Gitleaks, zizmor, Dependabot, signierte Images,
  gehärtete Container und Hosts
- **Release-Gates und Blue/Green** mit Rollback; Canary als dokumentierte Option
- **Skalierung** über zustandslose App-Instanzen und Worker an einer Postgres-Queue – horizontal skalierbar, die
  Anzahl ist heute fest; Autoscaling nach Queue-Alter ist der nächste Schritt ([scaling.md](docs/scaling.md))

## Schnellstart

Voraussetzungen: Linux, macOS oder WSL2 mit Docker Engine und [mise](https://mise.jdx.dev).

```bash
mise trust && mise install   # alle Werkzeuge in fester Version
pnpm install
make doctor                  # prüft Voraussetzungen
make scan                    # dieselben Sicherheits-Scans wie in CI
make db-up && make test-db   # lokale Supabase, RLS-Tests, Migrations-Parität
make test-ingest             # Edge Function und Worker gegen die lokale Supabase
make up                      # App blau/grün, Worker, Sprachmodell → http://notebook.localhost:8080
                             # (lädt beim ersten Mal die Modelle, ~4 GB; ohne Modell: vorher make fake-llm)
make release                 # Blue/Green-Release von HEAD (Health- und Smoke-Gate, dann Umschalten)
make release QUELLE=ghcr     # dasselbe mit den in CI signierten Images (Gate Signatur, cosign)
make rollback                # zurück auf die vorherige Farbe
make e2e                     # Release-Prozess Ende-zu-Ende nachweisen (wie in CI)
```

Release, Rollback, Drift, Incident, Secrets und Migration-Backout: [docs/runbooks](docs/runbooks).
Massen-Ingestion messen: `scripts/last-ingest.sh 40` ([docs/scaling.md](docs/scaling.md)).

Cloud-Module (AWS-Organisation, Umgebungen dev/prod mit Worker, Vercel, Supabase, Cloudflare) werden nie
angewendet, nur geprüft ([ADR 0008](docs/adr/0008-cloud-nur-plan.md), [ADR 0010](docs/adr/0010-umgebungen-worker-edge.md)):

```bash
bash scripts/cloud-plan.sh management   # Plan ohne Konto: Dummy-Zugangsdaten, leerer State
bash scripts/cloud-plan.sh prod         # dito für eine Umgebung (Netz, Worker, Vercel, Supabase, DNS)
tofu -chdir=infra/modules/aws-org test  # Sicherheitsinvarianten mit mock_provider
```

Für die Worker-Hosts gibt es `infra/hardening/harden.sh` (SSH aus oder nur mit Schlüssel, ufw, auditd, sudo ohne
Freibrief; per cloud-init im Worker-Modul, fail-closed). CI wendet es auf frischen Ubuntu-Runnern an und prüft die
Wirkung mit `pruefen.sh`
([ADR 0009](docs/adr/0009-host-hardening.md)). Lokal nur auf einer Wegwerf-VM ausführen, nie auf dem eigenen Rechner.

## Bewusst nicht gebaut

Die Stellenanzeige warnt vor Überoptimierung. Diese Dinge sind entschieden, aber absichtlich nicht umgesetzt:

| Nicht gebaut | Warum | Ab wann |
|---|---|---|
| Kubernetes | Vercel, Supabase und eine Worker-Gruppe reichen; weniger Betrieb | eigene GPU-Inferenz ([ADR 0001](docs/adr/0001-plattform-ohne-kubernetes.md)) |
| Apply gegen echte AWS-Konten | kein Konto, kein Budget, öffentliches Repo | erster Kunde ([ADR 0008](docs/adr/0008-cloud-nur-plan.md)) |
| Canary | zu wenig Verkehr für aussagekräftige Vergleiche | messbarer Verkehr ([ADR 0004](docs/adr/0004-blue-green-und-canary.md)) |
| Autoscaling der Worker | mehr Worker helfen erst mit schnellerem Modell (gemessen) | GPU-Inferenz ([scaling.md](docs/scaling.md)) |
| Kontingente je Nutzer | offenes, akzeptiertes Risiko bei einer Handvoll Nutzer ([security.md](docs/security.md)) | vor der Öffnung für fremde Nutzer ([ADR 0005](docs/adr/0005-ingest.md)) |
| Eigener GPU-Betrieb | lokales CPU-Modell zeigt den Ablauf; eine GPU kostet ~900 USD/Monat | Dauerlast oder Daten dürfen das Haus nicht verlassen; vorher ein verwalteter Dienst ([scaling.md](docs/scaling.md#kosten-geschätzt)) |

## Roadmap

| Etappe | Inhalt | Stand |
|---|---|---|
| 1 | Repo-Grundlagen, Security-Scans (Gitleaks, Trivy, zizmor), Dependabot | ✅ |
| 2 | Datenbank, RLS, Token-Tests, Migrations-Parität | ✅ |
| 3 | Lokaler Stack mit OpenTofu, Blue/Green, Release-Gates | ✅ |
| 4 | App: Upload und Ingestion, Chat mit Zitaten, Löschen, Sentry, Oberfläche mit Handy-Ansicht ([DESIGN.md](DESIGN.md)) | ✅ |
| 5 | Release-Pipeline: GHCR, Trivy-Gate, SBOM, Signatur (cosign keyless), signierte Ende-zu-Ende-Strecke | ✅ |
| 6 | Cloud-Module (nur Plan): AWS-Organisation, OIDC, State, Host-Hardening, Worker und Edge | ✅ |
| 7 | Doku: Architektur, Sicherheit (STRIDE), Skalierung (gemessen), Runbooks für Incident, Secrets und Migration-Backout, Demo-Ablauf | ✅ |
| 8 | Zitate nachprüfbar (Auszug, Link zur PDF-Seite); Präsentation aus den Quellen im Hintergrund, als PDF druckbar ([ADR 0011](docs/adr/0011-praesentation.md)) | ✅ |

Dokumentation: [Architektur](docs/architecture.md) · [Sicherheit](docs/security.md) ·
[Skalierung](docs/scaling.md) · [Runbooks](docs/runbooks) · [Entscheidungen (ADRs)](docs/adr) ·
[Demo-Ablauf](docs/demo.md) · [Design](DESIGN.md)

## Mit Claude Code gebaut

Dieses Projekt wurde mit [Claude Code](https://claude.com/claude-code) entwickelt. Arbeitsweise:

- Jede Etappe ist ein Pull Request; ein unabhängiges Review prüft den Diff. Die Reviews liefen durch separate
  Agenten mit eigenem Kontext und sind deshalb nicht als GitHub-Reviews sichtbar; ihre Befunde stecken in den
  Commits des jeweiligen PRs.
- `main` ist geschützt: Änderungen nur per Pull Request mit grünen Pflicht-Checks.
- Merge und – sobald es echte Umgebungen gibt – Apply entscheidet ein Mensch. Technisch durchsetzbar ist das nur,
  wenn Agenten mit einer eigenen Identität ohne Merge-Rechte arbeiten; in diesem Solo-Repo ist es eine Arbeitsregel.
