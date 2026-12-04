# Design: „Werkbank“

Die Oberfläche ist ein Arbeitswerkzeug: Quellen links, Gespräch rechts, sachlich, hell, ein Akzent. Gewählt aus
drei Entwürfen (Werkbank, Lesesaal, Leitstand). Umgesetzt in einem Stylesheet ohne Framework:
`apps/web/app/stil.css`.

## Grundsätze

- **Ein Akzent.** Blau für Aktionen, eigene Fragen und Zitatnummern. Farbe trägt nie allein Bedeutung: Jeder
  Status steht als Text in der Pill.
- **Ohne JavaScript benutzbar**, außer dem Chat selbst: Hochladen, Löschen, Erneut versuchen und der
  Lösch-Dialog sind Formulare; der Fortschritt kommt per Meta-Refresh.
- **Keine erfundenen Daten.** Angezeigt wird nur, was die Datenbank liefert (keine Seitenzahlen oder
  Fortschrittsbalken ohne Quelle).
- **Antworten sind reiner Text** (kein Markdown, keine Links, keine Bilder): Schutz gegen Prompt-Injection
  ([security.md](docs/security.md)).
- **Keine externen Ressourcen.** Systemschrift (Inter, falls installiert), keine Web-Fonts, kein CDN: kein
  Drittanbieter-Request, passt zur CSP.
- **Nur hell** (`color-scheme: light`), damit Formularelemente im Dark-Mode des Geräts nicht dunkel auf hellem
  Grund erscheinen.

## Tokens

| Token | Wert | Verwendung |
|---|---|---|
| `--grund` | `#f6f7f9` | Seitenhintergrund |
| `--flaeche` | `#ffffff` | Karten, Kopfzeile, Eingaben |
| `--linie` / `--linie-stark` | `#e5e7eb` / `#d1d5db` | Rahmen / Knopf-Rahmen |
| `--rahmen-feld` | `#8c939d` | Eingabefelder, Upload-Feld (3,1:1 auf Weiß, WCAG 1.4.11) |
| `--text` / `--text-leise` | `#111827` / `#4b5563` | Text / Nebentext (7,6:1 auf Weiß) |
| `--akzent` / `--akzent-dunkel` | `#1d4ed8` / `#1e3a8a` | Knöpfe, Links, eigene Fragen / Hover |
| `--ok-*` | `#166534` auf `#dcfce7` | Status „bereit“ |
| `--arbeit-*` | `#1e40af` auf `#dbeafe` | Status „wird verarbeitet“, Hinweise |
| `--warten-*` | `#374151` auf `#f3f4f6` | „wartet“, „Upload abgebrochen“ |
| `--fehler-*` | `#991b1b` auf `#fee2e2`, Rahmen `#fecaca` | „fehlgeschlagen“, Meldungen, Gefahrenzone |
| `--radius` / `--radius-klein` | 10 px / 8 px | Karten / Knöpfe |

Alle Textfarben erreichen mindestens 4,5:1 auf ihrem Grund.

## Komponenten

| Klasse | Was | Regeln |
|---|---|---|
| `.kopf` | Marke, Brotkrumen (`nav`, `aria-current`), E-Mail, Abmelden | Auf dem Handy eine Zeile ohne Brotkrumen (der Titel steht im `h1`, die Marke führt zur Übersicht); die E-Mail kürzt mit Ellipsis, voll im `title` |
| `.knopf` / `.knopf-leise` / `.knopf-text` | primär / Rahmen / Textknopf | Mindesthöhe 44 px (Textknopf: Höhe statt Fläche); `.knopf-gefahr` nur für endgültiges Löschen |
| `.pill` | Status einer Quelle | Farbe über `li[data-status=…] .pill`, nie ein zweites `data-status` (die Skripte zählen es) |
| `.hochladen` | Datei-Feld mit Hinweis | Gestrichelter Rahmen, `::file-selector-button` gestaltet |
| `.quellen` | Liste der Quellen | Fehlertext unter dem Titel, Aktionen als Textknöpfe mit eindeutigem `aria-label` |
| `.gefahrenzone` | Notebook löschen | `details` ohne JS; während der Verarbeitung ein Link (der Refresh würde es zuklappen) |
| `.blase.frage` / `.blase.antwort` | Gespräch | Frage rechts im Akzent, Antwort links als Karte mit `.zitate` (`[n] Titel, S. x`) |
| `.zitate` (`zitat.js`) | Beleg je Zitat | `details` ohne JS: aufgeklappt der zitierte Abschnitt; bei PDFs ein Link „Im PDF öffnen (S. x)“ auf `/quellen/<id>/datei#page=x` (Handy-Browser ignorieren die Seite oft) |
| `.eingabe` | Frage stellen | Textarea + Knopf; die Live-Region sagt nur „Antwort läuft“ und „fertig“ an |
| `.praes-karte` | Präsentation im Quellen-Panel | Nur sichtbar, wenn eine Quelle bereit ist; Status als Text, Link zur Folienseite, kein `data-status` |
| `.folienleiste` | Präsentation „Folienleiste“ | Ab 900 px Leiste links (`15rem`, `aria-current`) und Folie (16:9 als Mindestmaß, wächst mit dem Text); darunter `.zitate.folie-quellen` mit den Belegen der Folie. Unter 900 px Aufklapper „n · Titel“ statt Leiste, Zurück/Weiter je halbe Breite. Folienwahl per Link `?folie=n`, alle Folien im HTML (`.folie-aus` auf dem Bildschirm verborgen) |
| Druck (`@media print`) | „Als PDF speichern“ | Druckdialog des Browsers: alle Folien, eine je Seite, A4 quer; Kopf, Leiste und Knöpfe ausgeblendet, Belege zugeklappt |
| `.meldung` | Fehler (`?fehler=`) | Steht über den Spalten, ist also auf dem Handy in beiden Ansichten sichtbar |

## Layout und Handy

- **Ab 900 px:** zwei Spalten (`23rem | 1fr`) mit eigenem Scrollbereich; der Verlauf beginnt unten
  (`column-reverse`).
- **Unter 900 px:** eine Spalte, Umschalter „Quellen · n | Chat“ (`aria-pressed`; ohne JS ein GET-Formular). Beide Panels bleiben im HTML,
  der Chat bleibt montiert, damit eine laufende Antwort beim Umschalten nicht abbricht. Die Wahl steht in
  `?ansicht=` und übersteht so den Meta-Refresh. Ohne Wahl startet die Ansicht bei den Quellen, solange etwas
  verarbeitet wird, keine Quelle da ist oder eine Fehlermeldung steht, sonst beim Chat. Nach dem Löschen einer
  Quelle leitet die Route mit `?ansicht=quellen` zurück.
- Die Panel-Überschrift „Quellen · n“ ist auf dem Handy nur für Screenreader da, der Umschalter nennt sie schon.
- Lange Titel und Dateinamen brechen um (`overflow-wrap: anywhere`), Grid-Spalten sind `minmax(0, 1fr)`.
- Geprüft bei 390 px und 1280 px.

## Verträge mit den Skripten

`scripts/smoke.sh` und `scripts/last-ingest.sh` lesen das HTML. Bei Änderungen erhalten:

- `<a href="/notebooks/<id>">Titel</a>`: `href` als letztes Attribut, der Titel direkt dahinter.
- Genau ein `data-status` je Quelle, genau ein Formular `action="/quellen/<id>/loeschen"` je Quelle; es leitet
  auf `/notebooks/<id>?ansicht=quellen` zurück.
- `data-rolle` an jeder Nachricht, `data-zitate` an der Zitatliste, die E-Mail des Nutzers auf der Startseite.
- Folienseite: `data-praesentation` (`keine`, `pending`, `processing`, `ready`, `failed`) genau einmal, `data-folie="n"`
  an jeder Folie.
