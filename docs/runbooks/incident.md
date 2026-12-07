# Runbook: Incident

**Wann:** Nutzer können etwas Wesentliches nicht tun, Daten könnten falsch oder offengelegt sein, oder ein Alarm
schlägt an und ist nicht in wenigen Minuten erklärt. Im Zweifel einen Incident ausrufen: Abblasen kostet nichts.

## Schweregrad

| Stufe | Beispiel | Reaktion |
|---|---|---|
| **SEV1** | Daten eines Nutzers für andere sichtbar; Geheimnis öffentlich; App für alle nicht erreichbar | Sofort, alles andere ruht. Kommunikation nach außen innerhalb 1 h |
| **SEV2** | Upload oder Chat für alle kaputt; Ingest steht (Queue wächst); Release hängt halb | Innerhalb 30 min, bis behoben |
| **SEV3** | Einzelne Quellen `failed`, langsame Antworten, ein Worker ersetzt sich ständig | Am selben Arbeitstag |

Ein möglicher Datenabfluss ist **immer SEV1**, auch wenn er unbestätigt ist. DSGVO: Eine Verletzung des Schutzes
personenbezogener Daten ist der Aufsicht binnen 72 h ab Kenntnis zu melden, **außer** sie führt voraussichtlich
nicht zu einem Risiko (Art. 33). Bei hohem Risiko sind zusätzlich die Betroffenen zu benachrichtigen (Art. 34). Das
entscheidet die Datenschutz-Verantwortung, nicht das Technik-Team allein; das Team liefert Fakten und Zeitleiste.

## Rollen

Auch zu zweit getrennt halten; allein: nacheinander, nicht gleichzeitig.

- **Incident Lead:** entscheidet, priorisiert, ruft das Ende aus. Repariert nicht selbst.
- **Operator:** untersucht und ändert. Kündigt jede Änderung vorher im Kanal an.
- **Kommunikation:** Statusmeldungen an Nutzer und Stakeholder, Zeitleiste mitschreiben.

## Ablauf

1. **Ausrufen:** Kanal `#inc-<datum>-<stichwort>` anlegen, Schweregrad und Lead nennen, Zeitleiste beginnen
   (UTC-Zeitstempel, wer was beobachtet oder getan hat).
2. **Beweise sichern** (bei Verdacht auf Abfluss oder Angriff zuerst): Logs abziehen, bevor ein Rollback oder
   `make up` Container ersetzt (`docker logs everlast-<dienst> > …`, Supabase-, Vercel- und CloudTrail-Logs des
   Zeitraums exportieren). Ersetzte Container nehmen ihre Logs mit.
3. **Eindämmen vor Ursache:** Den Schaden stoppen, bevor die Ursache klar ist.
   - Kam es mit einem Release? → lokal `make rollback`, in der Cloud `vercel rollback` ([rollback.md](rollback.md)). Ein Rollback ist billig, die
     Ursache kann man danach in der Preview untersuchen.
   - Geheimnis offen? → rotieren ([secrets.md](secrets.md)).
   - Mandantentrennung verletzt? → **in der Datenbank** eindämmen, nicht in der App: Nutzer erreichen PostgREST und
     Storage mit ihrem Token auch an der App vorbei. Die fehlerhafte Policy sofort korrigieren oder als Notbremse
     das Recht entziehen (`revoke select on public.<tabelle> from authenticated`; die App ist dann für diese Daten
     kaputt, aber dicht). Für Dateien wirkt das nicht: Eine zu weite Policy auf `storage.objects` muss selbst
     korrigiert oder entfernt werden. Danach Forward-Fix nach [migration-backout.md](migration-backout.md).
   - Queue läuft voll, Modell überlastet? → Modell-Server entlasten oder vergrößern. Mehr Worker helfen nur, wenn
     das Modell nicht der Engpass ist ([scaling.md](../scaling.md)). Eine Drossel je Nutzer gibt es noch nicht
     (ADR 0005).
4. **Untersuchen:**
   - Lokal: `docker logs everlast-<dienst>`, `curl --connect-to ::127.0.0.1:8080 http://notebook.localhost/api/health`,
     `scripts/tofu.sh plan -detailed-exitcode` (Drift?), Queue-Tiefe:
     `docker exec supabase_db_everlast psql -U postgres -c "select * from pgmq.metrics('ingest')"`.
   - Cloud: Sentry (Release = Git-SHA, Tag `farbe`), Vercel-Logs, Supabase-Logs, CloudWatch-Alarme des Workers,
     CloudTrail für Änderungen.
5. **Beheben:** Forward-Fix per PR mit grünen Checks, auch unter Zeitdruck. Ausnahme nur für SEV1, und dann
   dokumentiert. Migrationen nur nach [migration-backout.md](migration-backout.md).
6. **Beenden:** Der Lead ruft das Ende aus, sobald die Wirkung für Nutzer vorbei ist und die Überwachung das zeigt.
7. **Nachbereiten:** Postmortem innerhalb von 5 Arbeitstagen (Vorlage unten), bei SEV1 und SEV2 immer.

## Statusmeldung (Vorlage)

> **[SEV2] Uploads werden nicht verarbeitet. Stand 14:20 UTC.** Seit 13:55 UTC bleiben neue Quellen in
> „Verarbeitung“. Bestehende Notebooks und der Chat funktionieren. Ursache wird untersucht, die letzte Änderung
> ist zurückgerollt. Nächstes Update 14:50 UTC.

Was betroffen ist, was nicht, was getan wird, wann das nächste Update kommt. Keine Vermutungen über die Ursache.

## Postmortem (Vorlage)

Blameless: Es geht um Systeme und Abläufe, nicht um Schuld. „Hätte besser aufpassen müssen“ ist keine Maßnahme.

```markdown
# Postmortem: <Titel>

- Datum, Dauer (Beginn der Wirkung bis Ende), Schweregrad
- Autor:innen, Review durch

## Zusammenfassung
Zwei, drei Sätze: was passiert ist, wen es traf, wie es endete.

## Wirkung
Betroffene Nutzer und Funktionen, Dauer, Datenverlust oder -abfluss (ja/nein/unklar), verletzte Ziele.

## Zeitleiste (UTC)
| Zeit | Ereignis |
|---|---|
| 13:42 | Release a1b2c3 umgeschaltet |
| 13:55 | Erste Quelle bleibt in „Verarbeitung“ (später aus Logs rekonstruiert) |
| 14:10 | Nutzermeldung, Incident ausgerufen (SEV2) |

## Ursache
Technische Kette bis zur Wurzel, nicht nur der Auslöser. Warum kam es durch Tests und Gates?

## Was gut lief / was nicht
Erkennung, Eindämmung, Kommunikation, Werkzeuge.

## Maßnahmen
| Maßnahme | Art (verhindern / erkennen / eindämmen) | Verantwortlich | Issue |
|---|---|---|---|
| Gate 2 prüft auch X | erkennen | … | #… |
```

## Hilfreiche Fragen

- Was hat sich zuletzt geändert? (Release, Migration, Konfiguration, Abhängigkeit, Anbieter)
- Betrifft es alle oder einzelne Nutzer, eine oder beide Farben?
- Ist die Datenbank betroffen? Ein Rollback der App dreht sie nicht zurück.
