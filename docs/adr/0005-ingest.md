# ADR 0005 – Ingest: Edge Function, Queue, isolierter Parser

- Status: angenommen
- Datum: 2026-12-04

## Kontext

Nutzer laden PDF- und Textdateien hoch. Diese Dateien sind nicht vertrauenswürdig: PDF-Parser sind eine klassische
Angriffsfläche, und eine Datei kann sehr groß oder absichtlich kaputt sein. Das Erzeugen der Embeddings dauert
Sekunden bis Minuten und darf weder einen Request blockieren noch verloren gehen. Die Queue (pgmq, ADR 0003) liefert
Nachrichten **mindestens einmal** aus.

## Entscheidung

**Prüfen vor dem Einreihen, in einer Edge Function** (`supabase/functions/register-source`, Deno).

- Ablauf: Formular → App-Route `/notebooks/<id>/quellen` → Edge Function. Die Route reicht den Body nur weiter.
- Die Function arbeitet mit dem **Token des Nutzers**:
  - Sie erkennt den Typ an den Magic Bytes. PDF bleibt PDF, Text muss gültiges UTF-8 ohne NUL sein; die Endung
    entscheidet nicht.
  - Sie prüft die Größe (20 MB) und vergibt einen sicheren Dateinamen.
  - Sie lädt die Datei nach `<uid>/…` hoch und legt die Quelle an. RLS entscheidet dabei, ob das Notebook dem Nutzer
    gehört; ein fremdes Notebook ergibt 403, die Datei wird wieder entfernt.
- Nur das Einreihen (`enqueue_source` bzw. `requeue_source`) läuft mit dem Service-Key. Die Nachricht enthält
  `source_id` und eine signierte URL mit 24 h Laufzeit.
- Die Grenze von 20 MB gilt an drei Stellen: Caddy (21 MB inkl. Overhead), App-Route und Function. Die Function
  weist Anfragen ohne `Content-Length` ab, sonst ließe sich die Vorabprüfung per `chunked` umgehen. Retry-Anfragen
  dürfen höchstens 4 KB groß sein. Lokal puffert Kong den Body und setzt die Länge; der Test belegt, dass
  übergroße chunked-Anfragen abgewiesen werden. Die 411-Prüfung greift nur ohne puffernden Gateway und ist deshalb
  nicht getestet.
- Die Upload-Route ist vom Next.js-Proxy ausgenommen. Der Proxy puffert Bodies nur bis 10 MB und schneidet größere
  stillschweigend ab. Die Session prüft die Function ohnehin selbst.
- `verify_jwt` ist für die Function aus. Das Gateway akzeptiert die neuen Supabase-Schlüssel dort nicht zuverlässig;
  die Function prüft den Nutzer selbst per `auth.getUser`.

**Worker ohne Schlüssel, Parser im Kindprozess** (`apps/worker`, Node).

- **Rechte:** Der Worker kennt nur die DB-Rolle `ingest_worker` (ADR 0003) und keinen Supabase-Schlüssel.
- **Download:**
  - Nur von `STORAGE_ORIGIN` mit dem Pfad `/storage/v1/object/sign/sources/` (gegen SSRF).
  - Ohne Redirects und mit Größengrenze beim Streamen.
  - Danach vergleicht er die SHA-256 mit der geprüften Prüfsumme. Weicht sie ab, wurde die Datei getauscht → `failed`.
- **Parser:** Er läuft in einem Kindprozess:
  - ohne Umgebungsvariablen;
  - im **Node-Permission-Model**: Er darf nur den Worker-Code und dessen Abhängigkeiten lesen, kein Netz, keine
    weiteren Prozesse. Das ist wichtig, denn Eltern- und Kindprozess laufen unter derselben UID. Ohne diese Sperre
    könnte der Kindprozess `/proc/1/environ` des Workers lesen, also das DB-Passwort, und sich selbst mit der
    Datenbank verbinden;
  - mit 384 MB Heap und SIGKILL nach 120 s;
  - mit pdf.js ohne `eval` und ohne Schriftladen, höchstens 500 Seiten.

  Ein kaputtes PDF beendet so höchstens den Kindprozess. Wer JavaScript im Parser ausführen kann, dem sind die
  direkten Wege zu Geheimnissen, Datenbank und Netz versperrt (per Test belegt). Das Permission Model ist laut
  Node-Doku aber **keine Sicherheitsgrenze** gegen Schadcode: Umgehungen gab es schon, und Prozesse derselben UID
  bleiben erreichbar (z. B. über `process._debugProcess`). Es erschwert den Angriff, mehr nicht. Die eigentliche
  Grenze ist der nächste Schritt: Parser unter eigener UID oder in einem eigenen Container ohne Netz und ohne
  Geheimnisse. Bis dahin begrenzen der gehärtete Container (read-only, keine Capabilities, non-root, kein Port) und
  die engen Rechte von `ingest_worker` den Schaden.
- **Zustellung und Wiederholung:**
  - pgmq-Sichtbarkeit 120 s, verlängert alle 60 s.
  - Bei SIGTERM gibt der Worker die Nachricht sofort wieder frei, ohne die Quelle als fehlgeschlagen zu markieren.
  - Endgültige Fehler setzen `failed` mit einer Meldung für den Nutzer, ebenso der dritte Fehlversuch.
  - Wurde eine Nachricht schon mehr als dreimal gelesen (Absturz mitten in der Arbeit), setzt der Worker `failed`,
    **bevor** er irgendetwas tut. So entsteht keine Endlosschleife.
- **Chunks:**
  - Höchstens 2000 Abschnitte je Quelle. Die Grenze wird vor dem ersten LLM-Aufruf geprüft.
  - Embeddings werden in Batches von 16 erzeugt; jedes Ergebnis muss 1024 Dimensionen haben.
  - Ersetzen in **einer Transaktion** (löschen, einfügen, `ready`). Eine doppelte Zustellung erzeugt dieselben
    Abschnitte, keine Duplikate.

**Retry** nur für fehlgeschlagene Quellen.

- Die Function prüft als Nutzer, dass die Datei noch genau die geprüfte ist (SHA-256). Ist sie es nicht → 409, neu
  hochladen.
- Dann reiht `requeue_source` in einer Transaktion neu ein: Status `pending`, Fehler gelöscht, Prüfsumme bleibt.

**Ein LLM-Anschluss:** Ollama-API über `LLM_BASE_URL`.

- In CI, e2e und Tests läuft ein deterministisches Test-Double (`tests/fake-ollama`, `make fake-llm`).
- Etappe 4c bringt einen Ollama-Container; optional ist ein eigener Server per gitignorierter `*.auto.tfvars`
  möglich.
- Das Embedding-Modell (`bge-m3`, 1024 Dimensionen) ist Teil des Schemas. Ein Modellwechsel heißt: alle Quellen neu
  einbetten.

**Function und Worker sind nicht blue/green.** Beide gibt es nur einmal, und sie arbeiten gegen dasselbe Schema wie
beide App-Farben. Für sie gilt deshalb dieselbe Expand/Contract-Regel wie für Migrationen.

- Die Nachricht bleibt abwärtskompatibel (nur `source_id` und `url`).
- Der Worker wechselt beim Release zusammen mit der neuen Farbe, **vor** Gate 2. Der Smoke-Test prüft also den
  neuen Worker; scheitert ein Gate, kommt der alte Worker zurück.
- Der Stand merkt sich je Farbe, mit welchem Worker sie released wurde. `make rollback` schaltet erst die App um und
  setzt danach, in einem eigenen Schritt, den Worker auf das Image der Ziel-Farbe. Ein fehlendes Worker-Image
  blockiert so nie den Rollback der App (Exit 7, Runbook).
- Die Function wird lokal direkt aus dem Arbeitsverzeichnis bedient. Sie ändert sich also mit dem Checkout und nicht
  mit dem Release; in der Cloud gehört `supabase functions deploy` vor das Umschalten.

## Konsequenzen

- Gate 2 hängt am LLM: Ohne erreichbares Embedding-Modell scheitert jedes Release am Smoke-Test. Das ist gewollt,
  denn ohne Ingest ist die App kaputt.
- Das DB-Passwort des Workers steht lokal in der Container-Umgebung (`docker inspect`) und in
  `infra/live/local/.runtime/` (gitignored). Für die Cloud ist dafür SSM Parameter Store vorgesehen (Etappe 6).
- Dependabot kennt Deno nicht. Die Function-Abhängigkeiten sind in `deno.json` gepinnt und per `deno.lock`
  festgeschrieben; sie werden von Hand aktualisiert.
- Gescannte PDFs (ohne Textebene) enden mit „Kein Text gefunden“, denn es gibt kein OCR.
- Die Zerlegung arbeitet mit festen Zeichenlängen und Überlappung an Wortgrenzen. Bessere Verfahren (nach Struktur,
  nach Semantik) lassen sich später austauschen, ohne das Schema zu ändern.
- Für eine Neuverarbeitung nach einem Modellwechsel gibt es noch keinen Mechanismus.
- Es gibt kein Kontingent pro Nutzer. Die Queue arbeitet der Reihe nach ab, also kann ein Nutzer mit vielen großen
  Uploads die Verarbeitung für alle verzögern. Über 24 h hinaus enden die betroffenen Quellen mit „nicht mehr
  abrufbar“ (Retry möglich). Nächster Schritt: offene Quellen pro Nutzer in der Function begrenzen (429), danach
  mehr Worker (`worker_count`).
- Der Healthcheck des Workers zeigt nur, dass die Event-Loop läuft. Eine hängende DB-Abfrage bemerkt er nicht;
  dagegen hilft erst eine Metrik zum Alter der Queue (Etappe 7).

## Nachweis

- `make test-ingest`:

  | Bereich | Tests |
  |---|---|
  | Function, Deno-Unit-Tests | 6 |
  | Zerlegung, Sperren des Parser-Prozesses | 6 |
  | Function mit echten Tokens | 15 |
  | Worker gegen echte DB und Storage | 9 |

  Die Function-Tests decken 401/403/413/415, übergroße Anfragen ohne Länge, kaputtes Formular, Typ aus dem Inhalt und Aufräumen ab, der Retry auch fremde und
  getauschte Dateien. Die Worker-Tests decken Text und PDF mit Seiten, Idempotenz, Prüfsumme, SSRF, zu viel Text ohne
  LLM-Aufruf, kaputtes und leeres PDF sowie `read_ct` ab.
- pgTAP: Rechte und Ablauf von `requeue_source`.
- Gate 2 jedes Releases, auch in `make e2e`: Upload → `ready` → Löschen, ohne Datei-Reste im Storage.
- `make e2e`: Nach dem Rollback läuft der Worker mit dem Image der Ziel-Farbe.
- Mutationstest beim Erstellen: Entfernte SSRF-, Prüfsummen- und `read_ct`-Prüfungen sowie pgmq-Aufrufe ohne Typ-Cast
  wurden jeweils von den Worker-Tests erkannt.
