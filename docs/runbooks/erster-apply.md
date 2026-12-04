# Runbook: Erster Apply der Cloud-Roots

**Status:** Nie ausgeführt. Die Cloud-Roots werden in diesem Projekt nur geplant (ADR 0008). Dieses Runbook
beschreibt, was ein echter erster Apply bräuchte, in welcher Reihenfolge und mit welchen Handgriffen, die nicht als
Code gehen.

## Voraussetzungen

- Ein neues AWS-Konto als Management-Konto mit MFA am Root-Benutzer. Den Root-Benutzer danach nicht mehr nutzen.
- Je Member-Konto eine eigene E-Mail-Adresse, z. B. `aws+dev@…`.
- OpenTofu und die übrigen Werkzeuge über `mise install`.
- Echte Werte in gitignorierten Dateien: `infra/live/<root>/<root>.auto.tfvars`. Die `beispiel.tfvars` zeigen die Form.

## Reihenfolge

| # | Root / Schritt | Warum hier |
|---|---|---|
| 1 | **Identity Center aktivieren** (Konsole, Region eu-central-1). ARN und Identity-Store-ID notieren | Die Instanz lässt sich nicht per API anlegen, wenn die Organisation noch nicht existiert. Eine Data Source bräuchte schon beim Plan Zugriff |
| 2 | **bootstrap** mit lokalem State: Backend-Block auskommentieren, `tofu init && tofu apply`. Danach Backend wieder einkommentieren, `tofu init -migrate-state` | Der Bucket für den State entsteht erst hier |
| 3 | Repo-Variable `AWS_APPLY_ROLE_ARN` setzen (Ausgabe `rollen.apply`). Environment `prod` anlegen: Deployment nur von `main`, Pflicht-Reviewer | Ab hier läuft der Apply über CI (`infra.yml`, manuell). Ohne die Variable ist der Job inaktiv. Die Plan-Rolle (`rollen.plan`) ist für einen PR-Plan gegen den echten State gedacht; den gibt es in `infra.yml` noch nicht, heute plant CI ohne Konto |
| 4 | **management** mit `trail = null` | Legt Organisation, OUs, Konten, SCPs, Identity Center und Budget an. Der Trail braucht den Bucket aus Schritt 5 |
| 5 | **log-archive** mit `konto_rolle_arn = arn:aws:iam::<log-archive-id>:role/OrganizationAccountAccessRole` | Bucket und KMS-Schlüssel für den Organisations-Trail. Die Policy erlaubt CloudTrail nur für diesen Trail (`aws:SourceArn`) |
| 6 | **management** mit `trail` = Ausgabe `trail` von log-archive | Organisations-Trail für alle Konten und Regionen, mit Log-Validierung |
| 7 | Nutzer in Identity Center anlegen und den Gruppen `plattform-admins` bzw. `entwickler` zuordnen | Personen gehören nicht in den Code |
| 8 | **dev**, dann **prod** (ab Etappe 6c) (je `konto_rolle_arn` des Workload-Kontos). Tokens als Umgebungsvariablen: `CLOUDFLARE_API_TOKEN`, `VERCEL_API_TOKEN`, `SUPABASE_ACCESS_TOKEN` | Netz, Worker, Vercel, Supabase, DNS. Danach Schritte 9 bis 11 |
| 9 | Supabase: `supabase link --project-ref <ref>`, `supabase db push` (Migrationen aus dem Repo), `supabase functions deploy register-source`. Passwort der Rolle `ingest_worker` setzen (wie `scripts/worker-passwort.sh`) | Schema und Funktionen kommen wie lokal aus dem Repo, nicht aus OpenTofu |
| 10 | Worker-Parameter setzen: `aws ssm put-parameter --overwrite --type SecureString --name <worker_ssm_pfad>/<NAME> --value …` für `PGHOST` (Session-Pooler, IPv4), `PGPORT=5432`, `PGDATABASE`, `PGUSER=ingest_worker.<ref>`, `PGPASSWORD`, `LLM_BASE_URL`, `EMBED_MODEL`, `STORAGE_ORIGIN`, `SENTRY_DSN`. Danach Instance Refresh | Geheimnisse nie im State. Der Host liest sie beim Start des Dienstes |
| 11 | `supabase_publishable_key` in `<umgebung>.auto.tfvars` eintragen, Root erneut anwenden. Erstes Deployment: `vercel deploy --prod --skip-domain` → Gates → `vercel promote` | Der Schlüssel existiert erst mit dem Projekt |

## Prüfen

- `aws organizations list-accounts`: vier Konten, `ACTIVE`.
- In einem Member-Konto `aws ec2 describe-instances --region us-east-1` → `AccessDenied` (SCP Regionen).
- CloudTrail-Logs im Bucket des Log-Archivs, `aws cloudtrail validate-logs` ohne Fehler.
- `tofu plan` in jedem Root: keine Änderungen.

## Zurück

- **Konten** schließt OpenTofu nie (`close_on_deletion = false`, `prevent_destroy`). Ein Konto zu schließen ist eine bewusste Handlung in der Konsole, mit 90 Tagen Karenz.
- **Supabase-Projekt** und **Organisation** sind mit `prevent_destroy` geschützt.
- Alles andere lässt sich per `tofu destroy` des jeweiligen Roots entfernen, in umgekehrter Reihenfolge.
