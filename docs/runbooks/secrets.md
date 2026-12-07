# Runbook: Geheimnisse und Rotation

**Wann:** Planmäßig (siehe Spalte „Turnus“), wenn ein Geheimnis möglicherweise offengelegt wurde (Log, Screenshot,
Commit, ausgeschiedene Person) oder wenn gitleaks bzw. GitHub Push Protection anschlägt.

**Grundsatz:** Ein offengelegtes Geheimnis wird **zuerst ersetzt, dann untersucht**. Aus der Git-Historie entfernen
reicht nie: Wer klonen konnte, hat es. Nach jeder Notfall-Rotation ein Incident anlegen ([incident.md](incident.md)).

## Bestand

| Geheimnis | Wo es liegt | Wer es nutzt | Turnus |
|---|---|---|---|
| **Lokal** | | | |
| State-Passphrase | `infra/live/local/.runtime/state-passphrase` (0600, gitignored) | `scripts/tofu.sh` | bei Verdacht |
| Passwort `ingest_worker` | `infra/live/local/.runtime/worker-db-passwort`; in der DB nur als SCRAM-Hash | Worker-Container | bei Verdacht |
| Supabase-Schlüssel | Demo-Schlüssel der CLI, öffentlich bekannt | App, Function, Tests | nicht rotierbar: Ports schützen ([security.md](../security.md#lokaler-stack-was-dort-anders-ist)) |
| Sentry-DSN (optional) | `infra/live/local/sentry.auto.tfvars.json` (gitignored) | App, Worker | bei Verdacht |
| **Cloud (nur geplant)** | | | |
| Passwort `ingest_worker` | SSM `SecureString` unter `/<name>/<umgebung>/worker/PGPASSWORD`, eigener KMS-Schlüssel | Worker-Instanzen | 90 Tage |
| Supabase-DB-Passwort (`postgres`) | Im State (verschlüsselt, KMS); danach im Passwort-Manager und als CI-Secret `SUPABASE_DB_PASSWORD` | Migrationen (`supabase db push`) | 90 Tage |
| Supabase Secret Key | Supabase (Edge Function bekommt ihn als Umgebung) | `register-source` (nur Einreihen) | 90 Tage |
| Supabase Publishable Key | Vercel-Umgebung | Browser, App | kein Geheimnis, RLS schützt |
| Vercel Bypass-Secret | Vercel-Projekt, State, CI-Secret | Gate vor `vercel promote` | 90 Tage |
| Sentry-DSN | Vercel-Umgebung (sensitive), SSM | App, Worker | bei Verdacht |
| Provider-Tokens für `tofu apply` (Cloudflare, Vercel, Supabase) | Nur Umgebungsvariable der Person, die applied | `tofu apply` | kurz befristet ausstellen |
| `VERCEL_TOKEN` | GitHub-Environment `dev` bzw. `prod` (Secret); auf das Team begrenzt, mit Ablaufdatum | `deploy.yml`: nur pull, deploy, promote; nicht in der Umgebung des Builds | 90 Tage |
| `SUPABASE_ACCESS_TOKEN` | GitHub-Environment `dev` bzw. `prod` (Secret); persönliches Token, gilt für alle Projekte des Kontos | `deploy.yml`: Migrationen, Function | 90 Tage |
| `SUPABASE_DB_PASSWORD`, `VERCEL_BYPASS` | GitHub-Environment `dev` bzw. `prod` (Secret), Kopie der Werte oben | `deploy.yml` | mit dem Original |
| `TFVARS_*` | GitHub-Environment `aws-management` (Secrets) | `infra.yml` Apply | bei Änderung |
| AWS-Zugriff | **keine Schlüssel**: OIDC-Rollen für CI, Identity Center für Menschen; SCP verbietet IAM-Access-Keys | – | – |
| KMS-Schlüssel | AWS | State, Trail, Worker-Parameter | automatisch jährlich |

## Lokal

**Passwort `ingest_worker`:**

```bash
rm infra/live/local/.runtime/worker-db-passwort
bash scripts/worker-passwort.sh   # neues Passwort, in der DB nur der Hash
make up                           # Worker-Container mit neuem Passwort ersetzen
```

Zwischen den beiden Schritten verbindet sich der laufende Worker nicht neu. Quellen bleiben in der Queue und werden
danach verarbeitet.

**State-Passphrase:** Lokal den Stack mit der alten Passphrase abbauen, dann State und Passphrase verwerfen:

```bash
make down                                   # braucht die alte Passphrase noch
rm -f infra/live/local/terraform.tfstate* infra/live/local/.runtime/state-passphrase
make up && make release                     # scripts/tofu.sh erzeugt eine neue Passphrase
```

Nur die Passphrase löschen reicht nicht: Der alte State bliebe liegen und ist mit `enforced = true` unter der neuen
Passphrase unlesbar. Ist die alte Passphrase schon verloren: [drift.md](drift.md#state-passphrase-verloren). Umschlüsseln ohne Neuaufbau ginge mit
einem `fallback`-Block, der die alte Passphrase aus einer **zweiten Variable** liest (nie als Wert in `main.tf`,
das Repo ist öffentlich); das ist nicht eingebaut.

## Cloud

**Passwort `ingest_worker`** (Postgres kennt je Rolle nur ein Passwort):

1. Neues Passwort erzeugen und als Datei schreiben (`openssl rand -hex 32 | tr -d '\n' > datei`).
2. In der Datenbank setzen, nur als SCRAM-Hash wie in `scripts/worker-passwort.sh`, über die Migrations-Verbindung.
3. `aws ssm put-parameter --overwrite --type SecureString --key-id alias/everlast-<umgebung>-worker --name <pfad>/PGPASSWORD --value file://datei`
4. Instance Refresh mit denselben Einstellungen wie im Modul (sonst gelten die AWS-Standards: 90 % gesund, kein
   Auto-Rollback):
   `aws autoscaling start-instance-refresh --auto-scaling-group-name <asg> --preferences '{"MinHealthyPercentage":100,"MaxHealthyPercentage":200,"InstanceWarmup":600,"AutoRollback":true}'`.
   Neue Instanzen lesen den Parameter beim Start. Ein geänderter Parameter allein löst keinen Refresh aus.
5. Datei löschen.

Zwischen 2 und 4 können laufende Worker keine neuen Verbindungen öffnen. Die Arbeit bleibt in der Queue, Nutzer
sehen nur eine längere Verarbeitung. Ohne diese Lücke ginge es nur mit einer zweiten Login-Rolle, die per
Migration angelegt wird; die Soll-Liste in `scripts/db-sicherheit.sql` müsste sie dann kennen, sonst schlägt die
Paritätsprüfung an. Für einen Worker, dessen Arbeit ohnehin wartet, lohnt das nicht.

**Supabase Secret Key:** Die Function liest den Schlüssel `default` aus `SUPABASE_SECRET_KEYS`, den die Plattform
bereitstellt. Die neuen API-Schlüssel erlauben mehrere gleichzeitig: neuen Schlüssel anlegen, die Function auf ihn
umstellen und deployen, mit dem Smoke-Test prüfen (Upload wird eingereiht), dann den alten löschen. Ungeprüft, weil
es kein echtes Projekt gibt: wie die Plattform einen zweiten Schlüssel benennt. Vor dem ersten Einsatz ausprobieren.

**Supabase-DB-Passwort:** Im Dashboard zurücksetzen. OpenTofu ignoriert Änderungen daran (`ignore_changes`), es
gibt also keinen Diff. Der Wert im State bleibt der alte und ist danach wertlos. Das neue Passwort im
Passwort-Manager ablegen und das Secret `SUPABASE_DB_PASSWORD` in den Environments `dev`/`prod` ersetzen, sonst
scheitert `deploy.yml` beim `db push`.

**Vercel Bypass-Secret:** `tofu apply -replace=<pfad>.vercel_project_protection_bypass.gate` (Pfad per
`tofu state list | grep protection_bypass`) erzeugt ein neues Secret, das alte verfällt. Danach das CI-Secret
ersetzen. Bis dahin scheitert nur das Gate, nicht die laufende App.

**Provider-Tokens für `tofu apply`:** Im jeweiligen Dashboard widerrufen. Nichts im Repo oder State hängt an ihnen.

**CI-Tokens (`VERCEL_TOKEN`, `SUPABASE_ACCESS_TOKEN`):** Neues Token ausstellen, Environment-Secret in `dev` und
`prod` ersetzen, dann das alte widerrufen. Beide gehören zum Konto der Person, die das Deployment verantwortet.

**Person scheidet aus:** Zuweisungen im Identity Center entfernen, GitHub-Zugang und Reviewer-Rolle in den Environments
`aws-management`, `dev` und `prod` entziehen, Zugänge zu Supabase, Vercel, Cloudflare und Sentry löschen. Danach alles rotieren,
was die Person kannte: Supabase-DB-Passwort, Bypass-Secret und `TFVARS_*`, falls sie darin Werte gesehen hat.
Gehören `VERCEL_TOKEN` oder `SUPABASE_ACCESS_TOKEN` ihrem Konto, enden sie mit ihm: vorher neu ausstellen (oben).

## Prüfen

- Lokal: `make smoke` (Upload wird verarbeitet, also passt das Worker-Passwort).
- Cloud: Worker-Alarm „zu wenige Worker“ bleibt aus, `aws ssm get-parameter-history` zeigt die neue Version, der
  Smoke-Test gegen die Preview ist grün.
- Ein offengelegtes Geheimnis: Logs auf Nutzung im Zeitraum prüfen (Supabase-Logs, CloudTrail, Vercel-Logs).

## Was nicht hilft

- Commit mit dem Geheimnis per Force-Push entfernen: Der Wert ist trotzdem kompromittiert. Erst rotieren; ob die
  Historie bereinigt wird, ist danach eine eigene Entscheidung.
- Geheimnisse als GitHub-*Variable* statt *Secret*: Variablen stehen im öffentlichen Log.
