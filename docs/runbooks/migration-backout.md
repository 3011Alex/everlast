# Runbook: Migration zurücknehmen (Backout)

**Wann:** Eine Migration ist angewendet und verursacht Fehler: Die App scheitert an Spalten oder Rechten, Abfragen
sind langsam, Sperren blockieren, oder Daten sind falsch.

**Grundregel:** Es gibt keine Down-Migrationen. Ein Backout ist immer eine **neue** Migration (Forward-Fix).
Bestehende Migrationen werden nie geändert (CI: `migrations-append-only.sh`). Lokal, in dev und in prod laufen so
dieselben Dateien in derselben Reihenfolge, und die Paritätsprüfung bleibt aussagekräftig.

## Erst: Wo stehen wir?

Migrationen laufen in `release.sh` **vor** den Gates. Scheitert danach ein Gate, ist die App unverändert, aber das
Schema schon neu.

| Lage | Erste Maßnahme |
|---|---|
| Migration selbst schlug fehl | Die Supabase-CLI führt jede Datei in einer Transaktion aus, es ist also nichts halb angewendet. Fehler beheben, neues Release |
| Migration angewendet, Gate scheiterte | Alte Farbe läuft weiter. Ist sie mit dem neuen Schema gesund (Expand)? Dann in Ruhe Forward-Fix |
| Migration angewendet, umgeschaltet, Fehler | `make rollback`. Bei Expand/Contract läuft die alte Version mit dem neuen Schema ([rollback.md](rollback.md)) |
| Alte Version läuft **nicht** mit dem neuen Schema | Die Migration hat die Expand/Contract-Regel verletzt. Forward-Fix, der das Alte wiederherstellt, sofort |
| Daten falsch verändert | Schreibende Pfade in der Datenbank stoppen (Recht entziehen, siehe [incident.md](incident.md)), dann Wiederherstellung (unten) |

## Forward-Fix

```bash
pnpm exec supabase migration new backout_<was>   # neue Datei in supabase/migrations
# Inhalt: wie alle Migrationen mit  set lock_timeout = '5s'; set statement_timeout = '60s';
#         dann rückgängig machen, was stört – z. B. Spalte wieder nullable, Policy wiederherstellen, Index entfernen
make db-reset && make test-db                    # lokal: alle Migrationen von vorn, RLS-Tests, Parität
make lint-migrations                             # squawk: Sperren, Datenverlust
```

Dann PR mit grünen Checks und normales Release. Muster:

| Problem | Forward-Fix |
|---|---|
| `NOT NULL` ohne Default bricht alte Version | `alter column … drop not null` |
| Spalte umbenannt (verletzt Expand/Contract) | Alte Spalte wieder anlegen, per Trigger synchron halten, später korrekt in drei Schritten |
| Policy zu eng | Alte Policy wieder anlegen (aus der vorherigen Migration kopieren), RLS-Test ergänzen |
| Policy zu weit (Datenleck) | **SEV1** ([incident.md](incident.md)): Policy sofort korrigieren, notfalls direkt per SQL, danach als Migration nachziehen, damit Parität wieder stimmt |
| Index bremst Schreibzugriffe | `drop index` in einer neuen Migration. Neue Indizes auf großen Tabellen sperren beim Anlegen; `concurrently` geht in der Transaktion der CLI nicht (squawk warnt). Dann bewusst ein Wartungsfenster wählen |
| Funktion falsch | `create or replace function` mit dem alten Rumpf |

**Direkt per SQL** nur im SEV1-Fall. Die Paritätsprüfung (`db-parity.sh --ziel`) zeigt den Unterschied, bis die
Migration nachgezogen ist. Das ist gewollt: Eine ungeplante Änderung bleibt sichtbar. Die nachgezogene Migration muss
**idempotent** sein, denn in der betroffenen Umgebung ist die Änderung schon da: `drop policy if exists` vor
`create policy`, `create or replace function`, `if not exists`. Sonst scheitert genau dort das nächste Deployment.

## Migration hängt (Sperren)

Eine Migration wartet auf eine Sperre und blockiert dabei alle, die nach ihr kommen. `lock_timeout = '5s'` in jeder
Migration bricht sie vorher ab; dann einfach später erneut ausführen. Hängt trotzdem etwas:

```sql
select pid, state, wait_event_type, now() - xact_start as dauer, left(query, 80)
from pg_stat_activity where datname = current_database() order by xact_start;
select pg_blocking_pids(<pid>);   -- wer blockiert die wartende Abfrage?
select pg_cancel_backend(<pid>);  -- Abfrage abbrechen; erst wenn das nicht reicht: pg_terminate_backend
```

## Daten wiederherstellen

- **Cloud:** Supabase Point-in-Time-Recovery (Plan-abhängig) stellt das **ganze Projekt** auf einen Zeitpunkt
  zurück. Alles danach Geschriebene ist weg. Besser: PITR in ein neues Projekt, betroffene Zeilen herauskopieren und
  per Skript zurückschreiben.
- **Lokal:** keine Sicherung vorgesehen. `make db-reset` baut das Schema neu auf, Daten sind weg.
- Embeddings (`chunks`) lassen sich aus der Datei neu erzeugen: Quelle neu hochladen (Retry in der App gibt es nur
  für fehlgeschlagene Quellen).

## Vorbeugen

- Expand/Contract ([release.md](release.md#migrationen-expandcontract)): Contract frühestens zwei Releases später.
- squawk in CI findet Sperren und Datenverlust vor dem Merge.
