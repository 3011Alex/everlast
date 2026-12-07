# ADR 0008 – Cloud als Code, nur geplant: AWS-Organisation ohne Control Tower, OIDC, Plan ohne Konto

- Status: angenommen
- Datum: 2026-12-04

## Kontext

Die Cloud-Seite (AWS-Organisation, Worker, Vercel, Supabase, Cloudflare) soll als Code vorliegen und prüfbar sein,
ohne dass es echte Konten gibt: Es wird nichts angewendet. Gesucht ist ein Nachweis, der mehr ist als „sieht
plausibel aus“, aber keine Eigenlösung, die echte Konten nur simuliert.

## Entscheidung

**Organisation mit Organizations-as-Code statt Control Tower.**
- `modules/aws-org` legt alles selbst an, mit wenigen eigenen Teilen:
  - Organisation, zwei OUs (Security, Workloads), vier Konten;
  - zwei SCPs: nur EU-Regionen mit Ausnahmen für globale Dienste nach den aws-samples, und ein Grundschutz (Organisation nicht verlassen, keine IAM-User und keine Access-Keys);
  - zentrale Root-Verwaltung, Identity Center (Gruppen, Permission-Sets, Zuweisungen), Organisations-Trail, Budget.
- Control Tower bringt eine Landing Zone mit vielen eigenen Ressourcen (Config, StackSets, eigene Rollen). Die lässt sich nur teilweise als Code verwalten und nicht ohne Konto prüfen. Für vier Konten wäre das mehr Maschinerie als Nutzen.
- SCPs wirken nicht auf das Management-Konto. Dort laufen deshalb nur Organisation, Identity Center und Billing, keine Workloads.

**CI ohne langlebige Schlüssel.** `modules/aws-bootstrap` legt den GitHub-OIDC-Provider und zwei Rollen an. Ihr Vertrauen hängt allein am exakten `sub`-Claim (`StringEquals`, nie Wildcards):

| Rolle | `sub` | Rechte |
|---|---|---|
| plan | `repo:3011Alex/everlast:pull_request` | `ReadOnlyAccess` + `kms:Decrypt` für den State; State-Objekte nur von `bootstrap/` und `management/` (Deny); plant mit `-lock=false` |
| apply | `repo:3011Alex/everlast:environment:aws-management` | `AdministratorAccess` im Management-Konto; Environment nur von `main`, mit Freigabe |

- `aws-management` ist ein eigenes Environment und bewusst nicht `prod`. So kann kein App-Deployment die Rolle der Organisation annehmen.
- Dass das Environment nur von `main` deployt und eine Freigabe verlangt, ist eine GitHub-Einstellung, nicht Code. Das Runbook legt es deshalb an, bevor die Rolle existiert.
- Der Apply in `infra.yml` ist vorbereitet, läuft aber ohne die Repo-Variable `AWS_APPLY_ROLE_ARN` nie. Er besteht aus zwei Jobs mit je eigener Freigabe:
  1. Der erste Job plant und schreibt den Plan in die Zusammenfassung.
  2. Der zweite plant neu und wendet nur an, wenn sein Plan dem freigegebenen gleicht (Digest).

**Anmeldung von Personen:** nur über Identity Center.
- `plattform-admins` bekommen `AdministratorAccess` mit Sitzungen von einer Stunde.
- `entwickler` bekommen `ViewOnlyAccess`, nicht `ReadOnlyAccess`. Diese Richtlinie liest auch S3-Objekte und SSM-Parameter samt SecureStrings, etwa das DB-Passwort des Workers in prod.

**State.** Für jeden Cloud-Root gilt:
- Der State liegt in S3 mit SSE-KMS (eigener Schlüssel mit Rotation), mit Versionierung, nur über TLS und mit Locking per `use_lockfile` (kein DynamoDB).
- Clientseitige State-Verschlüsselung (wie lokal, ADR 0001) gibt es hier bewusst nicht. Der Zugriff ist ohnehin an IAM und KMS gebunden, und ein zweiter Schlüssel müsste genau dort wieder abgelegt werden.

**Nachweis ohne Konto.** Drei Prüfungen ersetzen den echten Apply.
1. `tofu test` mit `mock_provider` prüft die Sicherheitsinvarianten jedes Moduls, darunter:
   - SCP-Regionen samt Ausnahmen und SCPs an der Root;
   - exakter OIDC-`sub`, mit Negativtest gegen Wildcards;
   - Härtung der Buckets und KMS-Rotation.
2. `scripts/cloud-plan.sh` plant jeden Root mit Dummy-Zugangsdaten gegen einen leeren State. Das Ergebnis steht in der Job-Zusammenfassung von `infra.yml`. Das funktioniert nur, weil die Module keine Data Sources mit API-Aufrufen haben (`aws_caller_identity`, `aws_ami` …) und Policies per `jsonencode` gebaut werden.
3. `tflint` mit AWS-Regeln und Trivy-Misconfig (`security.yml`).

## Konsequenzen

- **Nicht geprüft** ist, was nur ein echtes Konto zeigt: Limits, Rechte zur Laufzeit, Reihenfolgen beim ersten Apply, Eigenheiten der APIs. Das Runbook [erster-apply.md](../runbooks/erster-apply.md) beschreibt die manuellen Schritte und die Reihenfolge.
- **Geheimnisse im State:** Wo ein Provider sie verlangt, stehen sie im State. Werte, die OpenTofu nicht braucht, setzt das Runbook direkt.
- **Was die Plan-Rolle liest:** Mit `ReadOnlyAccess` liest sie SSM-Parameter und Konfiguration im Management-Konto; dort liegen bewusst keine Workload-Geheimnisse. S3-Objekte liest sie nur eingeschränkt: Der State-Bucket enthält auch die States von dev und prod mit Geheimnissen (Supabase-DB-Passwort, Vercel-Bypass-Secret), deshalb erlaubt ihr ein expliziter Deny (`s3:GetObject*` außer auf `bootstrap/` und `management/`) nur diese beiden States – keine älteren Versionen der übrigen, keine Objekte anderer Buckets.
- **Wer an die Plan-Rolle kommt:** jeder, der einen PR aus einem Branch dieses Repos öffnet. Bei einem Team-Repo gehörten Plan-Läufe mit echtem State deshalb hinter eine Freigabe. Leserollen in Member-Konten bekämen `ViewOnlyAccess` plus gezielt den State.
- **Öffentliches Repo und CI-Apply:** Logs und Job-Zusammenfassungen sind öffentlich. Der Apply-Job zeigt daher vor der Freigabe nur Aktion, Adresse und die Namen geänderter Attribute. Ob eine SCP gelockert oder verschärft wird, sieht man dort nicht. Werte kommen über Secrets herein, Root-Outputs sind `sensitive`, die Ausgabe des Applys wird gefiltert. Fehlermeldungen von AWS können trotzdem Werte enthalten. Für echten Betrieb gehört der Apply deshalb in ein privates Ops-Repo oder auf einen Runner mit privaten Logs; dort kann der Freigebende den vollen Plan sehen.
- **Logs:** Die Logs des Organisations-Trails liegen im eigenen Log-Archiv-Konto, getrennt von den Workloads. Administratoren der Organisation können sie dort trotzdem löschen. S3 Object Lock oder eine SCP auf die Security-OU wäre der nächste Schritt. Der Trail protokolliert nur Management-Events: Wer ein Objekt im State-Bucket liest, zeigen erst S3-Data-Events für diesen Bucket. Ein S3-Zugriffs-Logging gibt es bewusst nicht (es bräuchte einen weiteren Log-Bucket).
- Member-Konten (dev, prod, log-archive) plant die Plan-Rolle des Management-Kontos nicht. Dafür bräuchte jedes Konto eine eigene Leserolle. Das ist der nächste Schritt, sobald es die Konten gibt.
