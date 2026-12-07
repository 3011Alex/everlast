# Skalierung

Was horizontal skaliert, was gemessen ist und wo der Engpass liegt. Kurzfassung: Die Plattform skaliert mit der
Zahl der Worker fast linear. Der eigentliche Engpass ist das Sprachmodell, und dort helfen mehr Worker nichts.

## Was skaliert wie

| Baustein | Lokal | Cloud (nur geplant) | Grenze |
|---|---|---|---|
| App | zwei Farben, je ein Container | Vercel, automatisch | Chat: ein laufender Chat je Nutzer und Instanz, zwei je Instanz (ADR 0006) |
| Worker | `worker_count` Container | ASG fester Größe (`worker_anzahl`, 0–20) | Modell-Server, Datenbank-Verbindungen |
| Queue | pgmq in Postgres | dito | Postgres; bei dieser Last weit entfernt |
| Datenbank | eine Instanz | Supabase-Compute, Pooler, Read Replicas | Vektorsuche exakt je Notebook (ADR 0003) |
| Modell | Ollama, `OLLAMA_NUM_PARALLEL=1` | eigener Inferenz-Server (`llm_base_url`) | **Rechenzeit je Text** |

Die App hält keinen Zustand, Sitzungen stehen in Cookies. Worker teilen sich die Arbeit über die Queue:
`pgmq.read` mit Sichtbarkeits-Timeout gibt jede Nachricht genau einem Worker. Fällt einer aus, wird seine Nachricht
nach Ablauf wieder sichtbar.

## Messung: Massen-Ingestion

`scripts/last-ingest.sh N` legt einen Testnutzer an und lädt N Textquellen über die App hoch. Gemessen wird die Zeit,
bis alle Quellen `ready` sind. Jede Quelle hat 20 Absätze aus Zufallswörtern (~19 KB, rund 20 Abschnitte, also zwei
Embedding-Aufrufe zu höchstens 16 Texten). Die Worker-Zahl stellt `bash scripts/tofu.sh apply -var worker_count=…` ein.

Umgebung: lokaler Stack unter WSL2 (24 Kerne), alles auf einem Rechner.

### 1. Plattform: Modell simuliert

Das Test-Double (`tests/fake-ollama`) rechnet 50 ms je Text, wie ein entfernter Embedding-Dienst, der parallel
bedient (`FAKE_EMBED_LATENZ_MS=50 make fake-llm`). So misst der Lauf Queue, Worker und Datenbank, nicht die CPU.

| Worker | Quellen | Upload | bis alle bereit | Durchsatz |
|---|---|---|---|---|
| 1 | 40 | 1,5 s | 48,9 s | 49 Quellen/min |
| 4 | 40 | 1,5 s | 13,9 s | 173 Quellen/min |
| 1 | 40 | 1,4 s | 49,7 s | 48 Quellen/min |
| 4 | 40 | 1,5 s | 13,8 s | 174 Quellen/min |

**4 Worker = 3,5-facher Durchsatz.** Die Wiederholung weicht um weniger als 2 % ab. Je Quelle braucht ein Worker
etwa 1,2 s, davon ~1 s simulierte Modellzeit. Zum Faktor 4 fehlen der Upload (in der Gesamtzeit enthalten) und die
Abfragepause: Ein Worker ohne Arbeit fragt die Queue erst nach 1 s wieder.

### 2. Engpass: echtes Modell auf der CPU

Derselbe Lauf gegen den Ollama-Container des Stacks mit `bge-m3` auf der CPU (`OLLAMA_NUM_PARALLEL=1`, Modell
vorher geladen), 10 Quellen:

| Worker | Quellen | Upload | bis alle bereit | Durchsatz |
|---|---|---|---|---|
| 1 | 10 | 0,4 s | 148,9 s | 4,0 Quellen/min |
| 4 | 10 | 0,3 s | 149,7 s | 4,0 Quellen/min |

**4 Worker = kein Gewinn.** Eine Quelle kostet rund 15 s Modellzeit, also etwa 0,7 s je Abschnitt. Das Modell
arbeitet die Anfragen nacheinander ab. Drei der vier Worker warten nur. Gegenüber Messung 1 ist der Durchsatz um
den Faktor 12 kleiner. Die Plattform hätte also Reserve, das Modell nicht.

## Folgerungen

- **Worker skalieren nach Queue-Alter, nicht nach CPU.** Ein Worker wartet fast nur auf das Modell, seine CPU sagt
  nichts. Das Signal ist das Alter der ältesten Nachricht (`pgmq.metrics('ingest')`, Spalte
  `oldest_msg_age_sec`). Nächster Schritt in der Cloud: Der Worker meldet es als CloudWatch-Metrik. Ein Alarm
  darauf ersetzt den Alarm „zu wenige Worker“, der eine dauerhaft scheiternde Härtung nur spät erkennt (ADR 0010),
  und eine Step-Scaling-Policy der ASG skaliert nach Rückstand je Worker.
- **Erst das Modell skalieren, dann die Worker.** Mehr Worker als parallele Modell-Slots erhöhen nur die
  Wartezeit. Hebel in dieser Reihenfolge: `OLLAMA_NUM_PARALLEL` bzw. Batchgröße am Modell-Server, GPU-Inferenz,
  ein verwalteter Dienst in der EU (z. B. Bedrock in eu-central-1). Das Embedding-Modell ist Teil des Schemas
  (1024 Dimensionen, ADR 0005): Ein Wechsel heißt alle Quellen neu einbetten.
- **Datenbank-Verbindungen im Blick behalten.** Jeder Worker hält bis zu zwei Verbindungen (Pool), über den
  Session-Pooler. Im Session-Modus belegt jede davon dauerhaft einen Platz im Pool, und der ist auf kleinen
  Compute-Stufen klein. 20 Worker heißen bis zu 40 Verbindungen: vorher Pool-Größe bzw. `instance_size` prüfen.
  Darüber: Transaktions-Pooler oder weniger, dafür parallel arbeitende Worker.
- **Präsentationen teilen sich das Modell mit Chat und Ingest** (ADR 0011). Bei `OLLAMA_NUM_PARALLEL=1` warten
  Chat-Antworten, solange ein Foliensatz entsteht, und ein Worker ist bis zu 15 min belegt. Lokal genügt das; mit
  mehreren Nutzern: mindestens zwei Worker und ein Modell-Server mit parallelen Slots.
- **Fairness vor Größe.** Ohne Kontingent je Nutzer kann ein großer Upload alle anderen verzögern (ADR 0005). Ein
  Limit für offene Quellen je Nutzer in der Edge Function kommt vor mehr Kapazität.
- **Chat:** Die Suche ist exakt je Notebook (btree auf `notebook_id`). Das bleibt bei einigen tausend Abschnitten
  je Notebook schnell. Darüber: HNSW mit iterativem Scan (pgvector ≥ 0.8). Lesende Last kann auf Read Replicas.
- **Cloudflare vor Vercel?** Bewusst nur DNS (ADR 0010): Vercel bringt Firewall, Rate-Limit und Cache selbst mit.
  Proxy einschalten erst, wenn ein konkreter Bedarf (z. B. Bot-Schutz über mehrere Dienste) die doppelte
  Konfiguration rechtfertigt.
- **Kubernetes** erst ab der Schwelle in [ADR 0001](adr/0001-plattform-ohne-kubernetes.md), etwa eigene
  GPU-Inferenz im Cluster mit KEDA auf die Queue-Tiefe.

## Kosten (geschätzt)

Grobe Monatskosten bei wenig Last: Listenpreise on-demand in eu-central-1, Stand 12/2026, ohne Gewähr, zuzüglich
Datenverkehr. Nie angewendet, also nicht gemessen.

| Posten | dev | prod | gesamt |
|---|---|---|---|
| NAT-Gateway (eins je Umgebung, ADR 0010) | ~38 USD | ~38 USD | ~76 USD |
| Worker t3.small (dev 1, prod 2) | ~17 USD | ~34 USD | ~51 USD |
| KMS, CloudWatch, Flow-Logs, Trail, EBS, NAT-IP | ~10 USD | ~15 USD | ~25 USD |
| Supabase Pro (eine Organisation, zwei Projekte) | | | ~35 USD |
| Vercel Pro | | | ~20 USD je Platz |
| Cloudflare (nur DNS) | | | 0 |
| **Summe ohne Modell** | | | **~210 USD** |
| Modell: eine GPU-Instanz 24/7 (g5.xlarge) | | | ~900 USD |

Der größte Posten ist das Modell. Ein verwalteter Dienst (z. B. Bedrock in eu-central-1) kostet nach Nutzung und
ist bei wenig Last günstiger, braucht aber einen zweiten LLM-Anschluss neben der Ollama-API und ein anderes
Embedding-Modell, also alle Quellen neu einbetten (ADR 0005). Eigener Betrieb lohnt bei Dauerlast oder wenn Daten
das Haus nicht verlassen dürfen.

## Selbst messen

```bash
FAKE_EMBED_LATENZ_MS=50 make fake-llm   # optional; ohne: echtes Modell
make up && make release                 # Modell-Wechsel gilt für Worker und beide Farben (release.md, Fallstricke)
bash scripts/tofu.sh apply -var worker_count=4
scripts/last-ingest.sh 40
make up                                 # zurück auf worker_count aus der Konfiguration (Standard 1)
```

Solange `worker_count` vom Standard abweicht, lehnt `make release` ab (Exit 6, offene Änderung im Plan). Zurück
zum echten Modell: `infra/live/local/llm.auto.tfvars.json` löschen, `docker rm -f everlast-fake-llm`,
`make up && make release`. Die Preview-Farbe (das Rollback-Ziel) zeigt danach noch bis zum nächsten Release
auf den Fake. `last-ingest.sh` löscht seinen Testnutzer samt Quellen; was in der Fake-Phase über die Oberfläche
hochgeladen wurde, hat Fake-Embeddings und muss neu hochgeladen werden.
