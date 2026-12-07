# ADR 0005 – Ingest: Edge Function, Queue, isolierter Parser

- Status: angenommen
- Datum: 2026-12-04 (gekürzt 2026-12-07; Details stehen in den Kommentaren von `register-source` und `apps/worker`)

## Kontext

Hochgeladene PDFs und Texte sind nicht vertrauenswürdig: PDF-Parser sind eine klassische Angriffsfläche. Embeddings
dauern Sekunden bis Minuten und dürfen weder einen Request blockieren noch verloren gehen. Die Queue (pgmq, ADR 0003)
liefert **mindestens einmal** aus.

## Entscheidung

- **Prüfen vor dem Einreihen, in einer Edge Function** (`register-source`) mit dem Token des Nutzers: Typ an den
  Magic Bytes, höchstens 20 MB (auch ohne `Content-Length`), sicherer Dateiname, Upload nach `<uid>/…`. RLS
  entscheidet, ob das Notebook dem Nutzer gehört. `verify_jwt` ist aus; die Function prüft den Nutzer selbst
  (`auth.getUser`). Die Upload-Route ist vom Next.js-Proxy ausgenommen, weil er Bodies über 10 MB still kürzt.
  Nur das Einreihen (`enqueue_source`, `requeue_source`) läuft mit dem
  Service-Key; die Nachricht enthält `source_id` und eine signierte URL (24 h).
- **Worker ohne Supabase-Schlüssel**, nur mit der DB-Rolle `ingest_worker`. Download nur von `STORAGE_ORIGIN` (gegen
  SSRF), ohne Redirects, mit Größengrenze; danach Vergleich der SHA-256 mit der geprüften Prüfsumme.
- **Parser im Kindprozess:** ohne Umgebungsvariablen, im Node-Permission-Model (kein Netz, keine Kindprozesse, kein Dateizugriff außer
  Code), 384 MB Heap, SIGKILL nach 120 s, pdf.js ohne `eval`, höchstens 500 Seiten. Das Permission Model ist laut
  Node **keine Sicherheitsgrenze**; es erschwert den Angriff. Die echte Grenze (eigene UID oder Container ohne Netz)
  ist der nächste Schritt; bis dahin begrenzen der gehärtete Container (read-only, ohne Capabilities, non-root,
  kein Port) und die engen Rechte von `ingest_worker` den Schaden.
- **Zustellung:** Sichtbarkeit 120 s, alle 60 s verlängert; bei SIGTERM sofort freigeben. Ab dem vierten Lesen setzt
  der Worker `failed`, bevor er arbeitet (keine Endlosschleife). Chunks werden in **einer Transaktion** ersetzt,
  doppelte Zustellung erzeugt keine Duplikate. Höchstens 2000 Abschnitte je Quelle.
- **Retry** nur für fehlgeschlagene Quellen und nur, wenn die Datei noch genau die geprüfte ist (sonst 409).
- **Ein LLM-Anschluss** über die Ollama-API (`LLM_BASE_URL`); in CI ein deterministisches Test-Double. Das
  Embedding-Modell (`bge-m3`, 1024 Dimensionen) ist Teil des Schemas.
- **Function und Worker sind nicht blue/green.** Für sie gilt Expand/Contract wie für Migrationen. Der Worker wechselt
  beim Release vor Gate 2 mit; ein Rollback setzt ihn auf das Image der Ziel-Farbe zurück.

## Konsequenzen

- Ohne erreichbares Embedding-Modell scheitert jedes Release an Gate 2 – gewollt, ohne Ingest ist die App kaputt.
- Ein Modellwechsel heißt: alle Quellen neu einbetten; einen Mechanismus dafür gibt es noch nicht.
- **Kein Kontingent je Nutzer:** Viele große Uploads eines Nutzers verzögern alle. Über 24 h hinaus enden betroffene
  Quellen mit „nicht mehr abrufbar“ (Retry möglich). Nächster Schritt: offene Quellen je Nutzer in der Function
  begrenzen (429), dann mehr Worker.
- Das DB-Passwort des Workers steht lokal in der Container-Umgebung (`docker inspect`) und in
  `infra/live/local/.runtime/` (gitignored); in der Cloud kommt es aus dem SSM Parameter Store.
- Kein OCR: gescannte PDFs enden mit „Kein Text gefunden“.
- Der Healthcheck des Workers sieht keine hängende DB-Abfrage; dafür braucht es eine Metrik zum Queue-Alter.
- Dependabot kennt Deno nicht; die Function-Abhängigkeiten sind per `deno.lock` gepinnt und werden von Hand
  aktualisiert.

## Nachweis

`make test-ingest` (Function mit echten Tokens, Worker gegen echte DB und Storage, Sperren des Parser-Prozesses),
pgTAP für `requeue_source`, Gate 2 jedes Releases (Upload → `ready` → Löschen ohne Reste). Ein Mutationstest hat
entfernte SSRF-, Prüfsummen- und `read_ct`-Prüfungen jeweils als Testfehler gezeigt.
