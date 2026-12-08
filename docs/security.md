# Sicherheit

Bedrohungsmodell nach STRIDE für die Bausteine aus [architecture.md](architecture.md). Details und Begründungen stehen
in den ADRs; hier steht, **wogegen** etwas schützt, **wo** es belegt ist und **was offen** bleibt.

## Vertrauensgrenzen

1. **Browser → App:** Nutzer sind authentifiziert, aber nicht vertrauenswürdig. Das gilt auch für ihre Dateien und
   Fragen.
2. **App → Supabase:** Die App arbeitet mit dem Token des Nutzers. Die Grenze zwischen Nutzern ist RLS, nicht der
   App-Code (ADR 0003).
3. **Queue → Worker → Parser:** Der Inhalt einer Quelle ist Angreifer-Material. Der Parser läuft deshalb isoliert
   von Geheimnissen und Netz (ADR 0005).
4. **Quelle → Modell → Antwort:** Text aus Quellen kann das Modell steuern wollen (Prompt-Injection, ADR 0006).
5. **CI → Registry → Release:** Nur Images, die `release.yml` auf `main` gebaut und signiert hat, kommen in ein
   signiertes Release (ADR 0002).
6. **Repo → Cloud:** Zugriff nur über OIDC-Rollen und Identity Center, keine dauerhaften Schlüssel (ADR 0008).

## STRIDE

| Bedrohung | Beispiel | Gegenmaßnahme | Nachweis |
|---|---|---|---|
| **S**poofing | Fremdes Token, gefälschte `owner_id` | Supabase Auth; Policies mit `(select auth.uid())`, `WITH CHECK` auf das referenzierte Notebook | RLS-Tests mit echten Tokens zweier Nutzer (`make test-db`) |
| | Gefälschtes Image im Release | `cosign verify` mit fester Workflow-Identität und Commit-SHA (Gate Signatur) | `make e2e` in `release.yml`: unsigniertes Image wird abgewiesen |
| | Formular-Request von fremder Seite (CSRF) | Origin-Prüfung in der App (`lib/supabase.js`), Session-Cookies `SameSite=Lax` | Smoke-Test prüft die Abweisung |
| **T**ampering | Datei nach der Prüfung tauschen | SHA-256 beim Einreihen, Worker vergleicht vor dem Parsen | Worker-Test „getauschte Datei“ |
| | Nachricht auf fremde Quelle umschreiben | `ingest_worker` darf nur `vt`/`read_ct` ändern, nichts einreihen | pgTAP und Soll-Liste der Rechte (`db-sicherheit.sql`) |
| | Schema am Repo vorbei ändern | Migrationen nur aus dem Repo, append-only; Paritätsprüfung | Paritäts-Negativtest in CI |
| | Infrastruktur am Code vorbei ändern | `plan -detailed-exitcode` vor jedem Release | Drift-Szenario in `make e2e` |
| **R**epudiation | Wer hat in der Cloud was geändert? | Organisations-Trail ins Log-Archiv-Konto; Member-Konten können ihn weder ändern noch löschen. Admins im Management-Konto schon, deshalb dort nur Identity Center, kein Alltagsbetrieb | `tofu test` (aws-org) |
| | Wer hat was released? | Signatur mit Workflow-Identität im öffentlichen Rekor-Log, SBOM-Attestation | `cosign verify` (Runbook release) |
| **I**nformation Disclosure | Fremde Quellen lesen | RLS auf allen Tabellen, Storage-Pfade `<uid>/…`, exakte Vektorsuche je Notebook | RLS-Tests inkl. Storage und RPC |
| | Originaldatei hinter einem Zitat-Link | `/quellen/<id>/datei` nur mit dem Nutzer-Token (RLS auf der Zeile, Storage-Policy auf der Datei), Text und Markdown als `text/plain` mit `nosniff`; PDFs inline nur für den Besitzer | Smoke-Test: eigene Datei, unbekannte ID 404; RLS-Tests inkl. Storage |
| | Fremde Präsentation lesen oder anfordern | `presentations` mit RLS; Anlegen nur `notebook_id` (Spaltenrecht), `WITH CHECK` auf eigenes Notebook und verarbeitete Quelle; Einreihen per Trigger, keine für Nutzer ausführbare Definer-Funktion; Worker liest Abschnitte nur für eine Präsentation in Arbeit (ADR 0011) | RLS-Tests, pgTAP-Invariante, Soll-Liste der Rechte |
| | Parser liest Geheimnisse des Workers | Kindprozess ohne Umgebung, Node-Permission-Model, Worker ohne Supabase-Schlüssel | Parser-Sperrtests |
| | Daten über Bild-URLs aus der Antwort abziehen | Antwort nur als Text (React escapt, kein Markdown), CSP `img-src 'self' data:` in Caddy | Unit-Test: Quelle kann die Abgrenzung im Prompt nicht schließen |
| | Fehlerberichte mit Nutzerdaten | Sentry ohne Header, Bodies, Cookies, IP (ADR 0007) | Unit-Test der Sentry-Konfiguration |
| | Geheimnisse im Repo | gitleaks, Push Protection; tfvars gitignored | `security.yml` |
| **D**enial of Service | Riesige oder kaputte Datei | 20 MB an drei Stellen, 500 Seiten, 384 MB Heap, SIGKILL nach 120 s, max. 2000 Abschnitte | Function- und Worker-Tests |
| | Endlosschleife durch Absturz | `read_ct`-Grenze setzt `failed`, bevor gearbeitet wird | Worker-Test |
| | Chat-Kosten treiben | Ein laufender Chat je Nutzer und Instanz (429), Frage ≤ 2000 Zeichen, 180 s; Cloud: Vercel-Firewall begrenzt `/api/chat` je IP (ADR 0006, 0010) | Code-Review; Firewall-Regel im Plan von `edge/vercel` |
| | Präsentationen in Serie anfordern | Je Nutzer läuft höchstens eine (Unique-Index), 15 min Zeitlimit, Ausgabe ≤ 1500 Token, kein Neuversuch bei unbrauchbarer Antwort | RLS-Test (gleichzeitige Anforderungen), Worker-Tests |
| | Ein Nutzer blockiert die Queue | **offen**: kein Kontingent je Nutzer (ADR 0005) | – |
| **E**levation of Privilege | Container-Ausbruch | non-root (Ausnahme Ollama: root, aber ohne Capabilities und ohne Port), read-only Root-FS, keine Capabilities, `no-new-privileges`, Speichergrenzen | Festgelegt in `local-stack`; jede Abweichung zeigt der Drift-Plan vor dem Release |
| | SSH auf Worker-Hosts | Kein Ingress, nur SSM; Härtung fail-closed (ADR 0009) | Hardening-Job auf frischem Ubuntu |
| | CI-Workflow kapern | Actions per SHA gepinnt, minimale `permissions`, kein `pull_request_target` | zizmor in `security.yml` |
| | Konto-Rechte ausweiten | SCPs: keine IAM-Access-Keys, EU-Regionen, Org nicht verlassen; Apply-Rolle nur aus dem GitHub-Environment `aws-management` (mit Freigabe) | `tofu test` (aws-org, aws-bootstrap) |

## Prompt-Injection

Quellen sind Daten, keine Anweisungen. Der Prompt grenzt sie ab, aber ein Modell lässt sich trotzdem überreden.
Deshalb zählt, was eine überredete Antwort anrichten kann:

- Das Modell hat **keine Werkzeuge** und sieht nur Quellen des eigenen Notebooks. Es kann also nichts ausführen und
  nichts Fremdes verraten.
- Die Antwort wird **nur als Text** dargestellt. Links, Bilder und Markdown gibt es nicht; die CSP sichert das ein
  zweites Mal ab.
- Zitate werden nur für Nummern gezeigt, die es im Prompt gab.
- Für Präsentationen gilt dasselbe: Der Worker kürzt und prüft die Modell-Ausgabe (nur bekannte Quellennummern),
  die Folien werden nur als Text dargestellt.

Was bleibt: Eine präparierte Quelle kann ihren eigenen Leser mit falschen Aussagen täuschen. Dagegen hilft nur, die
Zitate zu prüfen; die App zeigt dafür die Fundstelle.

## Bewusst ausgeschlossen

- **Keine URL-Quellen.** Ein Abruf beliebiger URLs durch den Server wäre ein SSRF-Kanal ins interne Netz (Metadaten-
  Dienst, Datenbank, Modell-Server). Der Worker lädt nur signierte URLs des eigenen Storage, ohne Redirects.
- **Kein OCR, keine Office-Formate.** Jeder zusätzliche Parser ist zusätzliche Angriffsfläche.

## Lokaler Stack: was dort anders ist

- **Demo-Schlüssel und offene Ports:** Die lokale Supabase nutzt die öffentlich bekannten Demo-Schlüssel der
  Supabase-CLI und das Standard-Passwort für Postgres. Caddy (die App) ist nur an `127.0.0.1` gebunden. Die
  Supabase-CLI bindet ihre Ports (API 54321, Postgres 54322, Studio 54323, Mailpit 54324) dagegen an **alle**
  Schnittstellen; `supabase/config.jsonc` bietet dafür keine Einstellung. Unter WSL2 mit NAT erreicht sie nur der
  Windows-Rechner selbst. Unter nativem Linux, mit WSL-Mirrored-Networking oder Docker Desktop sind sie im LAN
  erreichbar, samt Admin-Schlüssel. Abhilfe auf dem Host: `"ip": "127.0.0.1"` in `/etc/docker/daemon.json` (gilt
  für alle Container ohne eigene Bindung; danach Docker neu starten und Supabase neu anlegen:
  `pnpm exec supabase stop && make db-up`) oder eine Firewall-Regel. Nur in vertrauenswürdigen Netzen betreiben.
- **Skripte mit Admin-Schlüssel:** `smoke.sh` und `last-ingest.sh` brechen ab, wenn die Supabase-URL nicht lokal
  ist. Die Ingest-Tests holen ihre Ziele aus `supabase-env.sh`, laufen also nur faktisch lokal.
- **HTTP statt HTTPS:** Browser behandeln `*.localhost` als sicheren Kontext. TLS gibt es erst in der Cloud.
- **Eigener Modell-Server im LAN:** Ein per `llm_base_url` angebundener Server im Heimnetz ist eine ungesicherte
  Grenze. Die Verbindung ist unverschlüsselt und ohne Anmeldung, und jedes Gerät im selben Netz kann den Server
  ebenfalls nutzen. Quelltexte und Fragen gehen im Klartext dorthin. Für echte Daten gehört davor TLS mit
  Authentifizierung oder ein privates Netz. Adresse und Topologie stehen nur in gitignorierten Dateien.

## Bewusst hingenommen

- **Alerts in `tools/vercel`:** Die gepinnte Vercel-CLI bringt transitiv alte Versionen von `tar`, `undici`,
  `glob`, `minimatch` u. a. mit; auch die neueste CLI ändert daran nichts, Overrides wären Major-Sprünge ohne
  Testmöglichkeit. Die CLI läuft nur im (inaktiven) `deploy.yml` auf eigenem Code und entpackt keine fremden
  Archive. Die Dependabot-Alerts sind daher als „tolerable risk“ geschlossen. Neu prüfen, sobald `deploy.yml`
  aktiv wird oder Vercel die Abhängigkeiten anhebt (Dependabot beobachtet `tools/vercel` weiter).

## Offen

- Parser unter eigener UID oder in eigenem Container ohne Netz (ADR 0005, nächster Schritt).
- Kontingent je Nutzer für offene Quellen (429 in der Function).
- Aufräumjob für verwaiste Storage-Objekte nach Kontolöschung (ADR 0003).
- Cloudflare-Proxy mit WAF und Rate-Limit vor Vercel: bewusst nicht aktiv (ADR 0010), Abwägung in
  [scaling.md](scaling.md).
- Pentest und Abhängigkeits-Review durch Dritte: nicht erfolgt.

Sicherheitslücken bitte nicht als öffentliches Issue melden, sondern über *Security → Report a vulnerability* im
Repository.
