# Architektur

Ein NotebookLM-Klon: Quellen hochladen, mit ihnen chatten, Antworten mit Quellenangaben. Die App ist klein, der
Schwerpunkt liegt auf dem Betrieb drumherum. Entscheidungen und ihre Gründe stehen in den [ADRs](adr), Bedrohungen in [security.md](security.md), Messwerte zur
Skalierung in [scaling.md](scaling.md).

## Bausteine

| Baustein | Lokal (wird angewendet) | Cloud (nur geplant, ADR 0008/0010) |
|---|---|---|
| App (Next.js: UI, Chat-API) | Container `web-blue` / `web-green` hinter Caddy | Vercel, `fra1` |
| Auth, Postgres + pgvector, Storage, Queue (pgmq), Edge Function | `supabase start` | Supabase-Projekt, eu-central-1 |
| Ingest-Worker (Node) | Container × `worker_count` | EC2 Auto Scaling Group, gehärtet (ADR 0009) |
| Sprachmodell (Ollama-API) | Ollama-Container, Fake oder eigener Server | `llm_base_url` (eigener Inferenz-Server) |
| DNS, TLS | `*.localhost`, HTTP | Cloudflare (nur DNS), TLS bei Vercel |
| Infrastruktur als Code | `infra/live/local` (OpenTofu, Docker-Provider) | `infra/live/{bootstrap,management,log-archive,dev,prod}` |

## Lokal

```mermaid
flowchart LR
  B[Browser] -->|notebook.localhost:8080| C[Caddy]
  B -->|preview.notebook.localhost:8080| C
  C -->|aktive Farbe| WB[web-blue]
  C -->|inaktive Farbe| WG[web-green]
  WB & WG -->|Nutzer-Token, RLS| K[Kong]
  K --> A[Auth] & R[PostgREST] & S[Storage] & F[Edge Function<br/>register-source]
  R & F --> P[(Postgres<br/>pgvector, pgmq)]
  W[Worker × n] -->|Rolle ingest_worker| P
  W -->|signierte URL| S
  W & WB & WG -->|Embedding, Chat| L[Ollama / Fake]
```

- Die App (Caddy) ist nur an `127.0.0.1` gebunden. Die Ports der Supabase-CLI liegen auf allen Schnittstellen
  ([security.md](security.md#lokaler-stack-was-dort-anders-ist)). Der Worker hat keinen Port und keinen
  Supabase-Schlüssel.
- Container laufen ohne root (Ausnahme: Ollama), mit read-only Root-Dateisystem, ohne Capabilities und mit
  Speichergrenze.
- Welche Farbe aktiv ist, liest Caddy bei jedem Request aus einer Datei. Umschalten braucht keinen Reload
  (ADR 0004).

## Cloud (Ziel, nur geplant)

```mermaid
flowchart LR
  B[Browser] -->|DNS| CF[Cloudflare<br/>nur DNS, CAA]
  B -->|HTTPS| V[Vercel<br/>Next.js, Firewall, Skew Protection]
  V -->|Nutzer-Token| SB[Supabase EU<br/>Auth, Postgres, Storage, pgmq, Edge Function]
  subgraph AWS Workload-Konto je Umgebung
    ASG[Worker-ASG<br/>privat, kein Ingress, SSM] --> NAT[NAT-Gateway]
  end
  NAT -->|TLS verify-full, Pooler| SB
  NAT -->|Embedding| LLM[Inferenz-Server]
  V -->|Embedding, Chat| LLM
  subgraph AWS-Organisation
    MG[Management: Identity Center, SCPs, State] --- LA[Log-Archiv: Trail]
  end
```

Die Organisation (OUs, SCPs, Identity Center, Organisations-Trail), die OIDC-Rollen für CI und der State liegen als
Code vor. Geprüft wird per `tofu test`, mit einem Plan ohne Konto und mit Trivy. Was erst ein echtes Konto zeigt,
nennen ADR 0008 und 0010.

## Ablauf einer Quelle

```mermaid
sequenceDiagram
  participant B as Browser
  participant W as App
  participant F as Edge Function
  participant S as Storage
  participant Q as pgmq
  participant K as Worker
  participant L as Modell
  B->>W: Datei hochladen
  W->>F: weiterreichen (Nutzer-Token)
  F->>F: Magic Bytes, Größe
  F->>S: nach uid/… hochladen (RLS)
  F->>Q: einreihen (nur das mit Service-Key)
  K->>Q: lesen (Visibility-Timeout)
  K->>S: laden (signierte URL)
  K->>K: parsen im Kindprozess
  K->>L: Embeddings
  K->>K: Chunks ersetzen (eine Transaktion)
  K->>Q: archivieren
```

Der Chat läuft über die Route `/api/chat` mit dem Token des Nutzers: Frage einbetten → `match_chunks` (RLS) →
Antwort als Stream mit Zitaten (ADR 0006).

Eine Präsentation entsteht im Hintergrund: Die App legt mit dem Token des Nutzers eine Zeile in `presentations` an
(RLS prüft Notebook und verarbeitete Quellen), ein Trigger reiht sie in die Queue `praesentation` ein. Der Worker
holt eine Stichprobe der Abschnitte über `praesentation_abschnitte`, lässt das Modell per JSON-Schema Folien mit
Quellennummern schreiben, bereinigt sie und speichert das Ergebnis. Die Folienseite lädt neu, bis es fertig ist;
PDF über den Druckdialog (ADR 0011).

## Release

```mermaid
flowchart LR
  PR[Pull Request<br/>Pflicht-Checks] --> M[main]
  M --> RB[release.yml: bauen]
  RB --> T[Trivy-Gate, SBOM]
  T --> SG[cosign keyless]
  SG --> E2E[signierte Ende-zu-Ende-Strecke]
  E2E -.-> R[release.sh]
  R --> G0[Gate Signatur] --> G1[Gate Health] --> G2[Gate Smoke] --> U[Umschalten]
  U -.->|rollback.sh| A[vorherige Farbe]
```

Die Gates laufen gegen die inaktive Farbe, Umschalten ändert nur die Route. Migrationen folgen Expand/Contract,
ein Backout ist immer eine Forward-Fix-Migration ([Runbook](runbooks/migration-backout.md)).

## Prüfungen in CI

| Workflow | Prüft |
|---|---|
| `ci.yml` | Datenbank (Migrationen append-only, squawk, Supabase-Linter, pgTAP, RLS mit echten Tokens, Parität inkl. Negativtest), Unit-Tests Web, Ingest (Edge Function, Worker), Release Ende zu Ende (Blue/Green unter Last, Rollback, Drift, Gate-Negativtest) |
| `security.yml` | gitleaks, Trivy (Dateisystem, Konfiguration), zizmor |
| `infra.yml` | OpenTofu (fmt, validate, `tofu test`, tflint, Plan ohne Konto), Host-Hardening auf frischem Ubuntu |
| `release.yml` | Images bauen, Trivy-Gate, SBOM, Signatur, Release mit signierten Images |
