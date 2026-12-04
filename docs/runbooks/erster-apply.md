# Runbook: Erster Apply der Cloud-Roots

**Status:** Nie ausgeführt. Die Cloud-Roots werden in diesem Projekt nur geplant (ADR 0008). Dieses Runbook
beschreibt, was ein echter erster Apply bräuchte: die Reihenfolge, die Identität je Schritt und die Handgriffe,
die sich nicht als Code abbilden lassen.

## Voraussetzungen

- Ein neues AWS-Konto als Management-Konto, MFA am Root-Benutzer.
- Je Member-Konto eine eigene E-Mail-Adresse, z. B. `aws+dev@…`.
- Werkzeuge per `mise install`.
- Echte Werte stehen in gitignorierten Dateien (`infra/live/<root>/<root>.auto.tfvars`). Die `beispiel.tfvars` zeigen die Form.

## Reihenfolge

| # | Wer | Schritt | Warum |
|---|---|---|---|
| 1 | GitHub-Admin | Environment **`aws-management`** anlegen: Deployment nur von `main`, Pflicht-Reviewer | Die Apply-Rolle vertraut allein diesem Environment. Gäbe es die Rolle vor dem Environment, legte der erste Workflow mit `environment: aws-management` es **ohne** Schutzregeln an |
| 2 | Root-Benutzer (Konsole), danach nie wieder | Identity Center in eu-central-1 aktivieren. Dabei legt AWS die Organisation an (alle Features). Einen Admin-Benutzer anlegen und ihm von Hand ein Permission-Set **`Bootstrap`** mit `AdministratorAccess` im Management-Konto zuweisen. Der Name darf nicht `Administrator` sein, das legt Schritt 5 an. ARN der Instanz und Identity-Store-ID notieren | Identity Center für mehrere Konten braucht die Organisation. Der Code-Pfad für die Organisation übernimmt sie in Schritt 5 per Import |
| 3 | Admin per `aws sso login` | **bootstrap** mit lokalem State: Backend-Block auskommentieren, `tofu init && tofu apply`. Dann Backend wieder einkommentieren und `tofu init -migrate-state` | Der Bucket für den State entsteht erst hier |
| 4 | GitHub-Admin | Repo-Variable `AWS_APPLY_ROLE_ARN` (Ausgabe `rollen.apply`) setzen. Im Environment die **Secrets** `TFVARS_MANAGEMENT` und `TFVARS_LOG_ARCHIVE` setzen, jeweils mit dem Inhalt der tfvars. Variablen wären im öffentlichen Log lesbar | Ab hier geht der Apply auch über CI (`infra.yml`, manuell): Plan → Freigabe → Apply genau dieses Plans. Alternativ weiter lokal wie in Schritt 3 |
| 5 | Admin oder CI | **management**, mit `trail = null`. Vorher einmal lokal `tofu import module.org.aws_organizations_organization.org <o-…>` | Legt OUs, Konten, SCPs, Root-Verwaltung, Gruppen, Permission-Sets und Budget an. Der Trail braucht den Bucket aus Schritt 6 |
| 6 | Admin oder CI | **log-archive** mit `konto_rolle_arn = arn:aws:iam::<log-archive-id>:role/OrganizationAccountAccessRole`, `account_id`, `management_account_id`, `organization_id` (Ausgaben von management) | Bucket und KMS-Schlüssel für den Organisations-Trail |
| 7 | Admin oder CI | **management** mit `trail` = Ausgabe `trail` von log-archive | Organisations-Trail über alle Konten und Regionen, mit Log-Validierung |
| 8 | Admin (Konsole) | Personen in Identity Center anlegen und den Gruppen `plattform-admins` bzw. `entwickler` zuordnen | Personen gehören nicht in den Code |
| 9 | Admin (Konsole) | Die Zuweisung des Permission-Sets `Bootstrap` vom Admin-Benutzer auf eine Gruppe `notfall` umstellen: höchstens zwei Personen, MFA. Jede Nutzung steht im Organisations-Trail | Änderungen laufen ab jetzt über CI. Für Prüfen, Fehlersuche und Zurück bleibt ein bewusster, kleiner Notfallzugang |

## Prüfen

Mit dem Notfallzugang (`aws sso login`, Permission-Set `Bootstrap`):

- `aws organizations list-accounts`: vier Konten, `ACTIVE`.
- In einem Member-Konto `aws ec2 describe-instances --region us-east-1` → `AccessDenied` (SCP Regionen).
- Im Log-Archiv-Konto (Rolle `OrganizationAccountAccessRole`): Logs liegen im Bucket, `aws cloudtrail validate-logs --trail-arn <arn> --start-time …` meldet keine Fehler. Das Management-Konto darf den Bucket nicht lesen.
- `tofu plan` in jedem Root: keine Änderungen.

## Zurück

Mit dem Notfallzugang:

- **Organisation, Konten, State- und Trail-Bucket** sind mit `prevent_destroy` geschützt. Daran scheitert ein `tofu destroy` des ganzen Roots. Wer wirklich abbauen will, entfernt diese Ressourcen vorher per `tofu state rm` aus dem State, sie bleiben dann in AWS stehen. Den Rest baut danach `tofu destroy` ab, in umgekehrter Reihenfolge.
- **Konten** schließt OpenTofu nie (`close_on_deletion = false`). Ein Konto zu schließen ist eine bewusste Handlung in der Konsole, mit 90 Tagen Karenz.
