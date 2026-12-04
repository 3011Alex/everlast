# ADR 0011 – Präsentation aus den Quellen

- Status: angenommen
- Datum: 2026-12-05

## Kontext

Nutzer wollen aus den Quellen eines Notebooks einen Foliensatz, der sich zeigen und als PDF weitergeben lässt.
Jeder Punkt soll belegt sein wie im Chat (ADR 0006). Lokal rechnet ein kleines Modell auf der CPU: Ein Foliensatz
dauert Minuten, nicht Sekunden. Das passt nicht in eine Web-Anfrage (Proxy- und Plattform-Zeitlimits, abgebrochene
Verbindungen).

## Entscheidung

**Im Hintergrund, über dieselbe Plattform wie der Ingest:** eine Tabelle, eine Queue, der vorhandene Worker.

- **Anfordern = eine Zeile anlegen:** Die App legt mit dem Token des Nutzers eine Zeile in `presentations` an (nur
  `notebook_id`). Ein Trigger (SECURITY DEFINER, für Nutzer nicht ausführbar) reiht sie in die Queue
  `praesentation` ein. Eine RPC-Funktion für Nutzer wäre der naheliegende Weg gewesen. Die pgTAP-Invariante
  „keine SECURITY-DEFINER-Funktion in `public` ist für Nutzer ausführbar“ hat das verhindert, und das zu Recht:
  So bleibt RLS die einzige Prüfung.
- **RLS prüft alles beim Anlegen:** eigenes Notebook, Status `pending`, mindestens eine verarbeitete Quelle.
  Status, Titel, Folien und Besitzer sind für Nutzer nicht beschreibbar (Spaltenrechte). Lesen und Löschen nur die
  eigene.
- **Grenzen:** eine Präsentation je Notebook (`unique`), und je Nutzer läuft höchstens eine (partieller
  Unique-Index auf `owner_id` bei `pending`/`processing`). Eine zweite Anforderung scheitert mit 23505; die App
  zeigt „läuft schon“.
- **Worker:** Er liest die Abschnitte nur über `praesentation_abschnitte(id, max)`. Die Funktion ist SECURITY DEFINER,
  nur für `ingest_worker` ausführbar und liefert nur für eine Präsentation in Arbeit (`processing`). Abgeschlossene
  (`ready`, `failed`) kann der Worker nicht wieder öffnen (Update-Policy nur auf offene Zeilen). So bekommt er keinen
  allgemeinen Lesezugriff auf `chunks`. Die Grenze, die bleibt: Wer die Zugangsdaten des Workers hat, liest die
  Abschnitte der Notebooks, für die gerade eine Präsentation angefordert ist. Die Auswahl geht reihum über die
  Quellen (höchstens 12 Abschnitte, 10 000 Zeichen); bei vielen Quellen ist das eine Stichprobe, keine
  Zusammenfassung von allem.
- **Modell:** dasselbe Chat-Modell wie die App. Ollama erzwingt per JSON-Schema (`format`) die Form: Titel, 3–8
  Folien, je 1–4 Punkte mit Quellennummern. Die Antwort kommt als Stream: Ohne Stream schickt Ollama die
  Kopfzeilen erst am Ende, und Node bricht nach 300 s ohne Kopfzeilen ab – das eigene Zeitlimit griffe nie. Mit
  Stream gilt die 300-s-Grenze nur noch bis zum ersten Token (Warten auf Ollama, Modell laden, Prompt lesen). Die Antwort wird nachsichtig bereinigt: Längen kürzen, unbekannte
  Quellennummern verwerfen, leere Punkte streichen. Erst unter drei brauchbaren Folien gilt sie als gescheitert
  (`failed`, kein Neuversuch: ein kleines Modell scheitert am selben Prompt wieder).
- **Ingest hat Vorrang:** Der Worker liest zuerst die Ingest-Queue. Eine Präsentation läuft höchstens 15 min. Wird
  sie gelöscht, bricht der Worker innerhalb von 10 s ab und archiviert die Nachricht. Redelivery und Neuversuche
  folgen dem Muster aus ADR 0005 (`read_ct`, Visibility-Timeout).
- **Darstellung:** Folien und Belege nur als Text, wie im Chat (React escapt, kein Markdown). Die Folienseite
  braucht kein JavaScript: Folienwahl per Link (`?folie=n`), alle Folien stehen im HTML. „Als PDF speichern“ ist
  der Druckdialog des Browsers; das Druck-CSS zeigt alle Folien im Querformat, eine je Seite. Es gibt keinen
  PDF-Renderer auf dem Server, also keinen Headless-Browser im Image.
- **Modellwahl:** Das Modell der Präsentation kommt aus dem Stack (`CHAT_MODEL` am Worker), nicht aus der Farbe.
  Der Worker ist farblos; ein Rollback der App ändert es nicht.

## Konsequenzen

- **Ein Modell, eine Warteschlange:** Ollama rechnet lokal eine Anfrage nach der anderen. Während eine Präsentation
  entsteht, warten Chat-Antworten und Embeddings. Die App sagt das an. Abhilfe bei mehr Last: ein zweiter Worker
  (`worker_count`) und ein Modell-Server mit parallelen Slots oder GPU ([scaling.md](../scaling.md)).
- **Ein Worker ist während der Erstellung belegt:** Ingest-Nachrichten warten so lange. Bei einem Worker sind das
  bis zu 15 min. Lokal ist das vertretbar, in der Cloud läuft mehr als einer. Der Smoke-Test (Gate 2) wartet
  deshalb vor dem Upload, bis keine Präsentation mehr läuft.
- **Rollout-Reihenfolge:** Migration → Worker → App (wie in `release.sh`). Eine alte App kennt die Tabelle nicht
  und stört nicht. Ein alter Worker liest die Queue nicht. Eine angeforderte Präsentation bleibt dann `pending`,
  bis der neue Worker läuft, und der Nutzer kann sie löschen ([Runbook Rollback](../runbooks/rollback.md)).
- **Qualität:** Ein 2B-Modell schreibt brauchbare Gliederungen, aber nicht jede Aussage stimmt. Die Belege unter
  jeder Folie (Auszug, bei PDFs mit Seitenlink) sind deshalb Pflicht, nicht Dekoration. Ein größeres Modell über
  `llm.auto.tfvars.json` hilft spürbar.

## Nachweis

- **RLS-Tests (`make test-db`):** fremde Nutzer lesen, löschen, legen nicht an; der eigene Nutzer setzt weder
  Status noch Besitzer noch Inhalt; ohne verarbeitete Quelle 42501; zwei gleichzeitige Anforderungen ergeben genau
  einen 23505, eine weitere in einem zweiten Notebook ebenfalls (je Nutzer höchstens eine).
- **Soll-Liste der Rechte (`db-sicherheit.sql`):** Spalten, Queue und Funktion für `ingest_worker`.
- **Worker-Tests (`make test-ingest`):** fertig mit Belegen, Ersetzen, unbrauchbare Antwort → `failed` nach einem
  Aufruf, gelöscht während der Arbeit → Abbruch, Redelivery einer fertigen nur archivieren. Unit-Tests für Prompt,
  Kontextbudget, Injection-Abgrenzung, Bereinigung (Kürzen nach Codepoints) und das Lesen des Streams.
- **Gate 2 (`smoke.sh`):** CSRF 403; mit dem Fake-LLM bis „fertig“, drei Folien, Beleg mit dem Text der Quelle. Mit
  einem echten Modell: zweite Anforderung abgewiesen, Worker nimmt auf, Löschen während der Arbeit.
