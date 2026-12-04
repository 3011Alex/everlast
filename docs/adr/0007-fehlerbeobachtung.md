# ADR 0007 – Fehlerbeobachtung mit Sentry (serverseitig, ohne Nutzerdaten)

- Status: angenommen
- Datum: 2026-12-04

## Kontext

Fehler im Betrieb (Sprachmodell nicht erreichbar, Storage-Fehler beim Löschen, Worker-Abstürze) stehen bisher nur
in den JSON-Logs der Container. Sentry bündelt sie, zeigt Häufung und Release. Die App verarbeitet aber Inhalte,
die Nutzern gehören: Fragen, Antworten, Dateiinhalte, signierte Download-Links. Was bei Sentry liegt, erreicht kein
Löschen in der App.

## Entscheidung

- **Optional:** Ohne `SENTRY_DSN` wird das SDK nicht initialisiert und sendet nichts. Lokal setzt man die DSN in der
  gitignorierten `infra/live/local/sentry.auto.tfvars.json` (`{"sentry_dsn": "…"}`).
- **Nur serverseitig**, in Web-App (`instrumentation.js`: unbehandelte Fehler in Seiten und Routen) und Worker. Kein
  Browser-SDK: Die CSP erlaubt nur Verbindungen zur eigenen Herkunft, und Browser-Berichte brächten vor allem
  Nutzerdaten.
- **Ein SDK, eine Konfiguration:** `@sentry/node` mit den Optionen aus `packages/sentry` für beide. Das SDK wird
  immer geladen, nur `init` hängt an der DSN – so zeigt jeder Start, dass es im Image vollständig ist. In CI läuft
  das e2e mit einer DSN ohne Empfänger, damit auch der Weg mit `init` durch Gate 1 und 2 geht.
- **Keine Datensammlung:** Ab SDK v11 sammelt Sentry standardmäßig Header, Cookies, Bodies, DB-Parameter und die
  Werte lokaler Variablen im Stacktrace (dort stünden Fragen und Dateiinhalte). `dataCollection` schaltet jede
  Sammlung ausdrücklich ab; `beforeSend` entfernt als zweite Sicherung Anfrage-Details, Nutzer, Breadcrumbs und
  Frame-Variablen. Ein Test initialisiert das SDK mit diesen Optionen und prüft die vom SDK aufgelösten Werte: Ein
  neues Feld mit Standard „an“ nach einem SDK-Update fällt dort auf.
- **Was gemeldet wird:** unbehandelte Fehler der Web-App; Chat-Fehler außer Abbruch durch Client oder Zeitlimit;
  Fehler beim Löschen eines Notebooks; im Worker Betriebsfehler (nicht: „Datei nicht lesbar“ – das ist ein Problem
  der Datei und steht beim Nutzer) und Quellen, deren Verarbeitung mehrfach abgebrochen ist.
- **Release und Farbe:** `release` = Git-SHA, Tag `farbe` = blue/green. Die Web-App bekommt die DSN über die
  Farb-Umgebung – ein Wechsel kommt also erst mit einem Release (Gate 2 zeigt, dass die App damit startet; ob
  Berichte ankommen, prüft es nicht) und lässt sich zurückrollen; der Worker bekommt sie über OpenTofu.
- Der Worker beendet sich bei unbehandelten Promise-Ablehnungen weiterhin (Modus `strict`), Docker startet ihn neu.
  Ausnahme des SDK: `AbortError` beendet ihn nicht mehr.

## Konsequenzen

- Events enthalten pseudonyme IDs (Notebook, Quelle) und Fehlermeldungen, keine Inhalte.
- Das SDK vergrößert die Images (beim Worker rund 25 MB, u. a. durch Build-Werkzeuge, die `@sentry/node` mitbringt) –
  mehr Code, den Trivy prüft. Akzeptiert für ein verbreitetes, gepflegtes SDK.
- Mit echter DSN schickt auch ein lokales `make e2e` Berichte (Gate-Negativtests); vorher
  `sentry.auto.tfvars.json` beiseitelegen.
- Für die Cloud: Sentry-Organisation in der EU-Region, Auftragsverarbeitungsvertrag; DSN als Vercel-Umgebungsvariable
  bzw. SSM-Parameter des Workers.
- Bewusst offen: Edge Function `register-source` ohne Sentry (Fehler stehen in den Function-Logs); keine Source Maps
  (Stacktraces zeigen gebündelten Code); kein Tracing.
