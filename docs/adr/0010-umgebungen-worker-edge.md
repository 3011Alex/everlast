# ADR 0010 – Cloud-Umgebungen: Worker auf EC2, App auf Vercel, Supabase, DNS bei Cloudflare

- Status: angenommen
- Datum: 2026-12-04

## Kontext

Lokal läuft alles auf einem Rechner (ADR 0001). In der Cloud braucht es dieselben Bausteine je Umgebung (dev,
prod): App, Datenbank mit Auth und Storage, Ingest-Worker, DNS. Wie die Organisation (ADR 0008) wird auch das nur
geplant und getestet, nie angewendet.

## Entscheidung

**Ein Modul je Umgebung.** `modules/umgebung` setzt die Bausteine zusammen. `live/dev` und `live/prod`
unterscheiden sich nur in Werten. Jede Umgebung hat ein eigenes Workload-Konto und einen eigenen State.

**App auf Vercel** (`edge/vercel`), Region `fra1`, neben Supabase in eu-central-1.
- Deployments kommen aus CI, nicht aus einer Git-Verknüpfung: `vercel deploy --prod --skip-domain` → Gate → `vercel promote`. So bleibt das Release-Gate vor jedem Produktiv-Traffic (ADR 0004). Vorbereitet in `.github/workflows/deploy.yml` (inaktiv, nie gelaufen); das Gate dort prüft nur `api/health`, der volle Smoke-Test braucht die lokale Supabase.
- Previews und nicht beförderte Deployments sind geschützt. Das Gate erreicht sie mit dem Bypass-Header für Automatisierung; dessen Secret steht im State.
- Skew Protection: Alte Clients bekommen nach dem Umschalten noch ihre Assets.
- Die Vercel-Firewall begrenzt die Rate des Chat-Pfads. Jede Frage kostet Embedding und Inferenz.

**Supabase-Projekt in der EU** (`edge/supabase`).
- OpenTofu legt nur Projekt und Einstellungen an.
- Schema, Policies und Edge Functions kommen wie lokal aus dem Repo (`supabase db push`, `functions deploy`). Damit gibt es eine Quelle für lokal und Cloud, und die Paritätsprüfung (ADR 0003) gilt auch hier.
- `prevent_destroy` am Projekt.
- Bestätigungs-Mails brauchen ein eigenes SMTP. Das richtet das Runbook im Dashboard ein, damit das Passwort nicht im State steht.

**DNS bei Cloudflare, nur DNS** (`edge/cloudflare`, `proxied = false`).
- Vor Vercel geschaltet würde Cloudflare Vercels Firewall, Zertifikatsausstellung und Cache doppeln.
- Ein CAA-Eintrag erlaubt nur Let's Encrypt, das Vercel nutzt. Er gilt für die ganze Zone und gehört deshalb nur dem State von prod.

**Worker auf EC2 in einer Auto Scaling Group fester Größe** (`aws-worker`), nicht auf Fargate oder Lambda.
- Ein PDF zu parsen und einzubetten dauert Minuten und braucht Speicher. Das passt schlecht zu Lambda.
- Fargate wäre die Alternative ohne Hosts. Die Instanz zeigt aber die verlangte Host-Härtung (ADR 0009).
- Kein Port nach innen, keine öffentliche IP, kein SSH-Schlüssel. Zugriff über SSM Session Manager.
- IMDSv2 mit Hop-Limit 1: Container erreichen die Zugangsdaten der Instanzrolle nicht.
- Das Image wird per Digest gestartet und in `release.yml` signiert. Der Host prüft die Signatur beim ersten Boot
  (`cosign verify-attestation`, gleiche Identität wie lokal); ohne gültige Signatur fährt er herunter und wird
  ersetzt. Ohne Bindung an einen Commit: Ein älteres signiertes Image ginge durch, der Digest kommt fest aus den
  tfvars. Ein neues Image bedeutet ein neues Launch-Template und damit einen rollierenden Instance Refresh.
- **Fail-closed:** Der Worker startet erst, wenn `harden.sh` und `pruefen.sh` durchgelaufen sind. Sonst fährt die Instanz herunter, wird beendet und ersetzt.
- **Gesundheit:** Ist der Container dreimal in Folge nicht „healthy“ (Docker-Healthcheck, Herzschlag), meldet sich die Instanz bei der Gruppe als ungesund und wird ersetzt.
- **Instance Refresh:** Er startet erst neue Instanzen, dann beendet er die alten (100–200 %, dafür ist `max_size` doppelt so groß wie die feste Anzahl). Werden neue ungesund, etwa durch ein kaputtes Image oder fehlende Parameter, scheitert der Refresh und rollt automatisch zurück.

**Geheimnisse des Workers außerhalb des States.**
- Die SSM-Parameter legt das Runbook an, nicht OpenTofu. Verwaltete SecureStrings liest der Provider beim Refresh entschlüsselt in den State, auch mit `ignore_changes`.
- Verschlüsselt sind sie mit einem eigenen KMS-Schlüssel je Umgebung (Rotation). Die Instanz entschlüsselt nur mit diesem Schlüssel.
- Ihre Inline-Policy nennt nur den eigenen Pfad. Die Core-Policy für Session Manager erlaubt aber `ssm:GetParameter` auf alle Parameter des Kontos. Das ist hinnehmbar, weil jede Umgebung ein eigenes Konto hat.
- Derselbe Schlüssel verschlüsselt das Alarm-Topic. Mit dem AWS-verwalteten `aws/sns` könnten CloudWatch-Alarme das Topic nicht beliefern.

**Datenbank über das Internet nur per geprüftem TLS.**
- Der Worker erreicht Supabase über den Session-Pooler (IPv4).
- `PGSSLMODE=verify-full`, die Root-CA von Supabase kommt als Parameter `SUPABASE_CA_B64`. Ohne sie startet der Worker nicht.
- Ohne `PGSSLMODE` verbände sich `pg` unverschlüsselt.

**Netz:**
- VPC mit privaten Subnetzen in zwei Zonen und einem NAT-Gateway.
- Fällt die Zone des NAT-Gateways aus, stockt nur der Ingest; die Queue puffert, die App läuft auf Vercel weiter.
- Egress des Workers nur auf 443, 80 (Ubuntu-Pakete, per GPG signiert) und 5432. Die Ziele haben keine festen Adressen.

## Konsequenzen

- **Kein API-Aufruf im Plan:** Die Konto-ID kommt als Variable (`konto_id`), nicht per `aws_caller_identity`. Das AMI löst EC2 erst beim Start auf (`resolve:ssm:` auf Canonicals Parameter).
  - Neue Instanzen bekommen so das aktuelle Ubuntu.
  - Zwei Instanzen können verschiedene AMIs haben, bis der Instance Refresh sie angleicht.
- **VPC-Flow-Logs** (gesamter Verkehr nach CloudWatch, 90 Tage, AWS-verwaltete Verschlüsselung) sind Standard (`flow_logs = true`). Nur `beispiel.tfvars` schaltet sie für den Plan ohne Konto ab, weil das Registry-Modul die Konto-ID per API abfragt. Den Fall „aus“ belegt der Plan in CI, den Fall „an“ `tofu test` im Modul `umgebung`; Trivy prüft die Standard-Konfiguration, also mit Flow-Logs. Kosten: Ingest der Logs (rund 0,6 USD/GB) plus Speicher – bei wenigen Workern gering; günstiger wären S3 oder nur `REJECT`.
- **Geheimnisse im State:** Das DB-Passwort des Supabase-Projekts verlangt der Provider. Es steht im State, der mit KMS verschlüsselt ist (ADR 0008).
- **Apply über CI** ist für dev und prod nicht vorbereitet. Dafür bräuchte `infra.yml` je Umgebung eine Rolle im Workload-Konto und die Tokens für Cloudflare, Vercel und Supabase als Secrets. Bis dahin gilt das Runbook, und der Apply läuft mit dem Notfallzugang, weil der State im Management-Konto liegt.
- **Erster Apply mit `worker_anzahl = 0`:** Die Parameter entstehen erst danach. Eine Gruppe ohne Parameter liefe sonst in eine Ersatzschleife.
- **Alarm:** „Zu wenige Worker“ zählt laufende Instanzen. Eine dauerhaft scheiternde Härtung erkennt er nur, wenn die Ersatzschleife die Zahl lange genug unter das Soll drückt. Verlässlicher wäre ein Alarm auf das Alter der ältesten Nachricht in der Queue. Das ist der nächste Schritt, zusammen mit Skalierung nach Queue-Tiefe (`docs/scaling.md`).
- **Logs:** Wird eine Instanz ersetzt, sind ihr Journal und das cloud-init-Log weg. Ein Log-Versand (CloudWatch-Agent) ist der nächste Schritt.
- **Nicht geprüft**, das zeigt erst ein echtes Konto:
  - ob die Root-CA von Supabase auch den Pooler signiert;
  - ob CloudWatch beim Verschlüsseln über SNS die Bedingung `aws:SourceAccount` erfüllt, sonst kämen Alarme still nicht an;
  - ob der Host beim Boot github.com (cosign), Sigstore und GHCR erreicht; sonst fährt er herunter und wird ersetzt
    (fail-closed), laufende Instanzen sind nicht betroffen;
  - ob Flow-Logs mit den Bedingungen `aws:SourceAccount`/`aws:SourceArn` in CloudWatch ankommen (sonst still `DeliverLogsErrorMessage`);
  - ob der Instance Refresh bei ungesunden neuen Instanzen wie dokumentiert scheitert und zurückrollt.
