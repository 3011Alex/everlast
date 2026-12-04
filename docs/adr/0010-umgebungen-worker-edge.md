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
- Deployments kommen aus CI, nicht aus einer Git-Verknüpfung: `vercel deploy --prod --skip-domain` → Gate → `vercel promote`. So bleibt das Release-Gate vor jedem Produktiv-Traffic (ADR 0004).
- Skew Protection: Alte Clients bekommen nach dem Umschalten noch ihre Assets.
- Die Vercel-Firewall begrenzt die Rate des Chat-Pfads. Jede Frage kostet Embedding und Inferenz.

**Supabase-Projekt in der EU** (`edge/supabase`).
- OpenTofu legt nur Projekt und Einstellungen an.
- Schema, Policies und Edge Functions kommen wie lokal aus dem Repo (`supabase db push`, `functions deploy`). Damit gibt es eine Quelle für lokal und Cloud, und die Paritätsprüfung (ADR 0003) gilt auch hier.
- `prevent_destroy` am Projekt.

**DNS bei Cloudflare, nur DNS** (`edge/cloudflare`, `proxied = false`).
- Vor Vercel geschaltet würde Cloudflare Vercels Firewall, Zertifikatsausstellung und Cache doppeln.
- Ein CAA-Eintrag erlaubt nur Let's Encrypt, das Vercel nutzt.

**Worker auf EC2 in einer Auto Scaling Group fester Größe** (`aws-worker`), nicht auf Fargate oder Lambda.
- Ein PDF zu parsen und einzubetten dauert Minuten und braucht Speicher. Das passt schlecht zu Lambda.
- Fargate wäre die Alternative ohne Hosts. Die Instanz zeigt aber die verlangte Host-Härtung (ADR 0009).
- Kein Port nach innen, keine öffentliche IP, kein SSH-Schlüssel. Zugriff über SSM Session Manager.
- IMDSv2 mit Hop-Limit 1: Container erreichen die Zugangsdaten der Instanzrolle nicht.
- Das Image wird per Digest gestartet, signiert und geprüft in `release.yml`. Ein neues Image bedeutet ein neues Launch-Template und damit einen rollierenden Instance Refresh.
- **Fail-closed:** Der Worker startet erst, wenn `harden.sh` und `pruefen.sh` durchgelaufen sind. Sonst fährt die Instanz herunter, wird beendet und ersetzt.

**Geheimnisse des Workers außerhalb des States.**
- OpenTofu legt die SSM-Parameter nur an (`ignore_changes` auf den Wert), die Werte setzt das Runbook.
- Verschlüsselt sind sie mit einem eigenen KMS-Schlüssel je Umgebung (Rotation). Die Instanz darf nur ihre eigenen Parameter lesen und nur mit diesem Schlüssel entschlüsseln.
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
- **VPC-Flow-Logs fehlen noch.** Das Registry-Modul fragt dafür beim Plan die Konto-ID per API ab. Mit Konto ist es ein Schalter.
- **Geheimnisse im State:** Das DB-Passwort des Supabase-Projekts verlangt der Provider. Es steht im State, der mit KMS verschlüsselt ist (ADR 0008).
- **Apply über CI** ist für dev und prod nicht vorbereitet. Dafür bräuchte `infra.yml` je Umgebung eine Rolle im Workload-Konto und die Tokens für Cloudflare, Vercel und Supabase als Secrets. Bis dahin gilt das Runbook.
- **Alarm:** „Zu wenige Worker“ zählt laufende Instanzen. Eine dauerhaft scheiternde Härtung erkennt er nur, wenn die Ersatzschleife die Zahl lange genug unter das Soll drückt. Verlässlicher wäre ein Alarm auf das Alter der ältesten Nachricht in der Queue. Das ist der nächste Schritt, zusammen mit Skalierung nach Queue-Tiefe (`docs/scaling.md`).
- **Nicht geprüft:** ob die Root-CA von Supabase auch den Pooler signiert. Das zeigt erst eine echte Verbindung (Runbook, Prüfen).
