# ADR 0003 – Daten, Mandantentrennung und Ingest-Queue

- Status: angenommen
- Datum: 2026-12-03

## Entscheidung

**Row Level Security ist die Grenze zwischen Nutzern** – nicht der App-Code.

- Jede Tabelle in `public` hat RLS (per pgTAP erzwungen, auch für künftige Tabellen). `anon` hat keinerlei Rechte;
  die Default-Privilegien von `postgres` sind so gesetzt, dass künftige Tabellen, Sequenzen und Funktionen in
  `public` weder `anon` noch `authenticated` automatisch freigegeben werden.
- Tabellenrechte werden explizit vergeben, nicht über Supabase-Defaults: Nutzer lesen Chunks nur, ändern keinen
  Besitzer (Spaltenrecht nur auf `title`) und legen Quellen nur mit den Feldern an, die sie bestimmen dürfen –
  Status, Prüfsumme und Fehler sind für sie nicht beschreibbar.
- Beim Anlegen prüft `WITH CHECK`, dass das **referenzierte** Notebook dem Nutzer gehört – sonst könnte jemand eine
  Quelle oder Nachricht in ein fremdes Notebook schreiben, obwohl `owner_id` stimmt.
- Storage-Pfade beginnen mit der Nutzer-ID; Policies erlauben Lesen/Hochladen/Löschen nur im eigenen Ordner, kein
  Überschreiben.
- `sources.storage_path` ist per CHECK auf `<uuid>/<dateiname>` ohne `..` beschränkt, und die Policy verlangt, dass
  das Storage-Objekt existiert und dem Nutzer gehört. Ein reiner Präfix-Vergleich (`LIKE '<uid>/%'`) ließ
  `<uid>/../<fremde-uid>/datei` durch – im Review gefunden, jetzt per Test abgedeckt.

**Ingest über pgmq mit eigener Worker-Rolle.**

- Einreihen kann nur `service_role` über `enqueue_source(source_id, sha256, url)` (SECURITY DEFINER, fester
  `search_path`), nur für Quellen im Status `pending` und genau einmal (gesetzte Prüfsumme = eingereiht; ohne
  Prüfsumme verlässt eine Quelle `pending` nicht, per CHECK). Die Edge Function ruft das erst auf, nachdem sie als Nutzer
  die Quelle angelegt und die Datei geprüft hat (Magic Bytes); die Funktion speichert dabei die Prüfsumme. Ein
  Nutzer kann sie nicht vorab selbst setzen (im Review gefunden, jetzt per Test abgedeckt).
- Der Worker nutzt die Rolle `ingest_worker` (`NOLOGIN` in der Migration; Login und Passwort setzt
  `scripts/worker-passwort.sh` lokal, nur als SCRAM-Hash – das DDL-Log der lokalen Postgres sähe sonst Klartext): Queue lesen, verlängern, archivieren; Status setzen; Chunks schreiben – keine Notebooks, keine
  Nachrichten, keine Titel, Pfade oder Chunk-Inhalte lesen, kein RLS-Bypass, kein Supabase-Schlüssel. Die Datei
  holt er über eine signierte URL.
- pgmq-Funktionen laufen als Aufrufer. Der Worker bekommt nur `read`, `set_vt`, `archive` und die beiden internen
  Hilfsfunktionen, die diese aufrufen; in `q_ingest` darf er nur `vt`/`read_ct` ändern und (beim Archivieren)
  löschen. Er kann also nichts einreihen und keine Nachricht auf eine andere Quelle oder URL umschreiben. Als
  Konsument kann er Nachrichten verwerfen und Archiv-Einträge schreiben – das ist gewollt bzw. akzeptiert (das
  Archiv ist nur Protokoll). Ändert ein pgmq-Update die internen Aufrufe, schlägt
  der Worker-Test fehl und der Grant wird per neuer Migration ergänzt.
- pgmq liefert **mindestens einmal**: Der Worker muss idempotent schreiben (Chunks einer Quelle in einer
  Transaktion ersetzen) und bei langen Dokumenten die Sichtbarkeit verlängern.
- Zweite Queue `praesentation` (ADR 0011): Einreihen nur per Trigger, wenn ein Nutzer per RLS eine Präsentation
  anlegt. Abschnitte bekommt der Worker dort nur über `praesentation_abschnitte`, nur für eine Präsentation in
  Arbeit (abgeschlossene kann er nicht wieder öffnen); allgemeinen Lesezugriff auf `chunks` hat er weiterhin nicht.

**Parität heißt auch: Rechte, Rollen und Bucket.** `supabase db diff` übergeht Objekte von Extensions (pgmq),
Grants auf Tabellen anderer Eigentümer (`auth`, `storage`), Rollen und Bucket-Einstellungen (das sind Daten).
`scripts/db-sicherheit.sql` vergleicht mit einer Soll-Liste: Schema-, Tabellen-, Spalten- und Funktionsrechte von
`ingest_worker` in allen Schemas und auf alle pgmq-Objekte, Mitgliedschaften und Attribute der Worker-Rolle sowie Sichtbarkeit, Größengrenze
und MIME-Typen des Buckets. Es läuft in `db-parity.sh` mit – auch gegen andere Umgebungen (`--ziel`). Nicht
abgedeckt: Rechte von `anon`/`authenticated` in `auth`/`storage` (dort entscheidet RLS), Objekte, die
`supabase_admin` in `public` anlegt, Datenbank-/Parameterrechte und Rollen-Einstellungen sowie **neu angelegte
Rollen** (z. B. ein BI-Login mit `pg_read_all_data`). Solche Rollen kann nur ein Admin anlegen; eine Allowlist aller
Supabase-Rollen würde in der Cloud Fehlalarme erzeugen. Abhilfe dort: Audit-Log und Zugriffsreview.

**Vektorsuche exakt statt HNSW.** Mit RLS filtert Postgres erst nach der Nachbarsuche; ein globaler HNSW-Index
liefert bei vielen Mandanten pro Nutzer zu wenige Treffer. Gesucht wird innerhalb eines Notebooks
(btree auf `notebook_id`), das bleibt bei einigen tausend Chunks schnell. Nächster Schritt bei Bedarf: HNSW mit
iterativem Scan (pgvector ≥ 0.8) oder Partitionierung.

## Umgesetzt in Etappe 4b (ADR 0005)

- **Datei nach der Prüfung getauscht:** Ein Nutzer kann die Datei nicht überschreiben, aber löschen und neu
  hochladen. Der Worker vergleicht deshalb die heruntergeladene Datei mit `content_sha256` und setzt bei Abweichung
  `failed`.
- **SSRF über die URL in der Nachricht:** Der Worker ruft nur signierte URLs des eigenen Storage-Hosts ab.
- **Wiederholung nach Ablauf der signierten URL:** Ein Retry prüft in der Edge Function als Nutzer, dass die Datei
  noch die geprüfte ist; `requeue_source` (nur `service_role`, nur für `failed`) setzt die Quelle auf `pending` und
  reiht sie mit frischer URL neu ein. Die Prüfsumme bleibt, der Worker vergleicht weiter gegen sie.
- **Quelle löschen:** Die App löscht erst die Datei, dann die Zeile (Smoke-Test prüft: keine Reste im Storage).

## Bewusst offen

- **Verwaiste Storage-Objekte (DSGVO):** Die Kaskade der Datenbank erreicht den Storage nicht. Notebook-Löschen in
  der App räumt deshalb erst alle Dateien ab, dann die Zeilen (Smoke-Test prüft: keine Reste). Offen bleiben:
  Löschen eines Nutzerkontos (die Kaskade über `auth.users` lässt seine Dateien zurück) und eine Quelle, die genau
  zwischen Auflisten und Löschen hochgeladen wird. Dafür ist ein Aufräumjob geplant (Edge Function per `pg_cron`,
  entfernt Objekte ohne Quelle).
- Der Worker kann Statusübergänge wie `ready → processing` setzen (Neuverarbeitung); nur der Rücksprung auf
  `pending` ist ihm verwehrt.
- Akzeptiert: Nutzer können in ihrem eigenen Notebook Nachrichten mit Rolle `assistant` schreiben (betrifft nur
  eigene Daten); `supabase db lint` prüft nur `public`/`extensions`; kein Speicher-Kontingent pro Nutzer; keine
  Größengrenze für `messages.citations` (betrifft nur eigenen Speicher).

## Nachweis

- `make test-db`: 44 pgTAP-Tests (Invarianten und kompletter Worker-Ablauf als `ingest_worker`), 25 Zugriffstests
  mit echten Nutzer-Tokens (anon, A, B; inkl. Schreibversuchen über Mandantengrenzen, Pfad-Traversal, Storage),
  Migrations-Parität mit Selbsttest (Spalte, Grant, pgmq-Recht, öffentlicher Bucket, BYPASSRLS, Rollenmitgliedschaft
  und Storage-Recht am Repo vorbei werden erkannt).
- Mutationstest beim Erstellen: Drei absichtlich aufgeweichte Policies wurden jeweils von den Tests erkannt.
- `squawk` und `supabase db lint` in CI; Migrationen sind append-only.
