// Ingest-Worker: holt Nachrichten aus der pgmq-Queue „ingest“, lädt die geprüfte Datei über die signierte URL,
// zerlegt sie in Abschnitte, berechnet Embeddings (Ollama-API) und schreibt die Chunks. Aus der Queue
// „praesentation“ erstellt er Präsentationen aus den Quellen eines Notebooks (ADR 0011); Ingest hat Vorrang.
//
// Rechte: nur die Datenbank-Rolle ingest_worker (PG*-Umgebungsvariablen), kein Supabase-Schlüssel.
// Zustellung „mindestens einmal“: Chunks einer Quelle werden in einer Transaktion ersetzt (idempotent), die
// Nachricht erst danach archiviert. Abstürze zählt pgmq über read_ct mit.
import { fork } from 'node:child_process';
import { createHash } from 'node:crypto';
import { writeFileSync } from 'node:fs';
import pg from 'pg';
import { Agent, fetch as llmFetch } from 'undici';
import { PARSER_ARGS } from './kindprozess.js';
import { fehlerMelden, sentryLeeren, sentryStarten } from '@everlast/sentry';
import { zerlegen } from './zerlegen.js';
import { auswaehlen, bereinigen, MAX_ABSCHNITTE, NUM_CTX, NUM_PREDICT, promptBauen, SCHEMA, streamLesen } from './praesentation.js';

const umgebung = (name, standard) => {
  const wert = process.env[name] ?? standard;
  if (wert === undefined) throw new Error(`${name} fehlt`);
  return wert;
};
const LLM_BASE_URL = umgebung('LLM_BASE_URL');
const EMBED_MODEL = umgebung('EMBED_MODEL', 'bge-m3');
// Modell für Präsentationen: folgt dem Stack (Worker), nicht der Farbe der App (docs/runbooks/release.md)
const CHAT_MODEL = umgebung('CHAT_MODEL');
// Nur signierte URLs des eigenen Storage werden geladen (Schutz gegen SSRF über manipulierte Nachrichten)
const STORAGE_ORIGIN = new URL(umgebung('STORAGE_ORIGIN')).origin;
const MAX_CHUNKS = Number(umgebung('MAX_CHUNKS', '2000'));
const MAX_BYTES = 20 * 1024 * 1024;
const MAX_VERSUCHE = 3;
const VT_S = 120; // Sichtbarkeit einer gelesenen Nachricht; wird während der Arbeit alle 60 s verlängert
const DIMENSIONEN = 1024;
const QUEUE = 'ingest';
const QUEUE_PRAES = 'praesentation';
// Live zählt die Wartezeit beim GPU-Server mit – dort höher gesetzt (deploy/docker-compose.truenas.yml)
const PRAES_ZEITLIMIT_MIN = Number(umgebung('PRAES_ZEITLIMIT_MIN', '15'));
if (!(PRAES_ZEITLIMIT_MIN > 0 && PRAES_ZEITLIMIT_MIN <= 120)) throw new Error('PRAES_ZEITLIMIT_MIN: 1 bis 120');
const PRAES_ZEITLIMIT_MS = PRAES_ZEITLIMIT_MIN * 60_000;
sentryStarten({ beenden: true });

// Fehler, bei denen ein erneuter Versuch nichts ändert: Quelle sofort auf failed. Die Meldung sieht der Nutzer.
class Endgueltig extends Error {}

const db = new pg.Pool({ max: 2 });
// Verbindungsabbruch einer ruhenden Verbindung (z. B. DB-Neustart): protokollieren statt Absturz; der Pool baut neu auf
db.on('error', (e) => log('db_verbindung', { fehler: e.message }));
let stopp = false;
let aktuelleNachricht = null;
let kind = null;

const log = (ereignis, daten = {}) => console.log(JSON.stringify({ zeit: new Date().toISOString(), ereignis, ...daten }));

// Lebenszeichen für den Docker-Healthcheck (läuft, solange die Event-Loop nicht blockiert)
const herzschlag = () => writeFileSync('/tmp/herzschlag', String(Date.now()));
herzschlag();
setInterval(herzschlag, 10_000).unref();

process.once('SIGTERM', async () => {
  stopp = true;
  kind?.kill('SIGKILL');
  // Laufende Nachricht sofort wieder freigeben, statt die Sichtbarkeit ablaufen zu lassen
  if (aktuelleNachricht !== null) {
    await db.query('select pgmq.set_vt($1::text, $2::bigint, 0)', [aktuelleNachricht.queue, aktuelleNachricht.id])
      .catch(() => {});
  }
  await sentryLeeren();
  process.exit(0);
});

async function status(id, wert, fehler = null) {
  await db.query('update public.sources set status = $2, error = $3, updated_at = now() where id = $1', [id, wert, fehler]);
}

async function laden(url, erwarteteGroesse) {
  let u;
  try {
    u = new URL(url);
  } catch {
    throw new Endgueltig('Ungültige Download-Adresse');
  }
  if (u.origin !== STORAGE_ORIGIN || !u.pathname.startsWith('/storage/v1/object/sign/sources/')) {
    throw new Endgueltig('Unerlaubte Download-Adresse');
  }
  // Keine Weiterleitungen folgen: sonst ließe sich die Herkunftsprüfung über einen Redirect umgehen
  const res = await fetch(u, { redirect: 'error', signal: AbortSignal.timeout(60_000) });
  if (res.status === 400 || res.status === 404) throw new Endgueltig('Datei nicht mehr abrufbar – bitte erneut versuchen');
  if (!res.ok) throw new Error(`Download: HTTP ${res.status}`);
  const teile = [];
  let groesse = 0;
  for await (const teil of res.body) {
    groesse += teil.length;
    if (groesse > MAX_BYTES || groesse > erwarteteGroesse) throw new Endgueltig('Datei größer als angemeldet');
    teile.push(teil);
  }
  return Buffer.concat(teile);
}

function lesenImKindprozess(typ, daten) {
  return new Promise((resolve, reject) => {
    // Leere Umgebung, und per Permission Model weder Dateien außerhalb des Codes (auch nicht /proc/1/environ des
    // Workers mit dem DB-Passwort) noch Netz noch weitere Prozesse
    kind = fork(new URL('./parser.js', import.meta.url), [], {
      env: {},
      execArgv: PARSER_ARGS,
      serialization: 'advanced',
      stdio: ['ignore', 'ignore', 'inherit', 'ipc'],
    });
    const zeit = setTimeout(() => kind?.kill('SIGKILL'), 120_000);
    let erledigt = false;
    kind.once('message', (m) => {
      erledigt = true;
      if (m.fehler) reject(new Endgueltig('Dokument nicht lesbar'));
      else resolve(m.seiten);
    });
    kind.once('exit', () => {
      clearTimeout(zeit);
      kind = null;
      if (!erledigt) reject(new Endgueltig('Dokument nicht lesbar (Zeit- oder Speichergrenze)'));
    });
    kind.send({ typ, daten });
  });
}

// Aufrufe an das Sprachmodell. Live steht davor eine Warteschlange, die die Antwort-Header erst schickt, wenn die
// Anfrage dran ist; Nodes fetch gäbe nach 5 min ohne Header auf (headersTimeout). Die Dauer begrenzt das Signal.
// X-Ampel-Vorrang: Hier wartet ein Mensch (ohne Warteschlange wirkungslos).
const ohneZeitgrenze = new Agent({ headersTimeout: 0, bodyTimeout: 0 });
const llmAnfrage = (pfad, daten, signal) => llmFetch(`${LLM_BASE_URL}${pfad}`, {
  method: 'POST',
  headers: { 'Content-Type': 'application/json', 'X-Ampel-Vorrang': '1' },
  body: JSON.stringify(daten),
  signal,
  dispatcher: ohneZeitgrenze,
});

// Embeddings auf der CPU (num_gpu 0): bge-m3 ist klein, und eine GPU-Warteschlange davor lässt sie gleich durch
async function embeddings(texte) {
  const vektoren = [];
  for (let i = 0; i < texte.length; i += 16) {
    const stapel = texte.slice(i, i + 16);
    const res = await llmAnfrage('/api/embed', { model: EMBED_MODEL, input: stapel, options: { num_gpu: 0 } },
      AbortSignal.timeout(300_000));
    if (!res.ok) throw new Error(`Embeddings: HTTP ${res.status}`);
    const { embeddings: e } = await res.json();
    if (e?.length !== stapel.length || e.some((v) => v.length !== DIMENSIONEN)) {
      throw new Error(`Embeddings: unerwartete Antwort (Modell ${EMBED_MODEL} mit ${DIMENSIONEN} Dimensionen?)`);
    }
    vektoren.push(...e);
  }
  return vektoren;
}

async function chunksErsetzen(quelle, chunks, vektoren) {
  const c = await db.connect();
  try {
    await c.query('begin');
    await c.query('delete from public.chunks where source_id = $1', [quelle.id]);
    for (let i = 0; i < chunks.length; i += 200) {
      const teil = chunks.slice(i, i + 200);
      await c.query(
        `insert into public.chunks (source_id, notebook_id, owner_id, chunk_index, page, content, embedding)
         select $1, $2, $3, t.nr, t.seite, t.inhalt, t.vektor::extensions.vector
         from unnest($4::int[], $5::int[], $6::text[], $7::text[]) as t(nr, seite, inhalt, vektor)`,
        [
          quelle.id, quelle.notebook_id, quelle.owner_id,
          teil.map((_, j) => i + j),
          teil.map((ch) => ch.seite),
          teil.map((ch) => ch.text),
          vektoren.slice(i, i + 200).map((v) => `[${v.join(',')}]`),
        ],
      );
    }
    await c.query("update public.sources set status = 'ready', error = null, updated_at = now() where id = $1", [quelle.id]);
    await c.query('commit');
  } catch (e) {
    await c.query('rollback').catch(() => {});
    throw e;
  } finally {
    c.release();
  }
}

async function verarbeiten({ msg_id: msgId, read_ct: versuche, message }) {
  const id = message?.source_id;
  const archivieren = () => db.query('select pgmq.archive($1::text, $2::bigint)', [QUEUE, msgId]);
  const { rows } = await db.query(
    'select id, notebook_id, owner_id, mime_type, size_bytes, content_sha256 from public.sources where id = $1', [id]);
  const quelle = rows[0];
  if (!quelle) {
    log('quelle_geloescht', { msg_id: msgId });
    return archivieren();
  }
  // Abstürze (z. B. Speicher) erreichen keinen Fehlerpfad – deshalb vor der Arbeit zählen
  if (versuche > MAX_VERSUCHE) {
    await status(id, 'failed', 'Verarbeitung mehrfach abgebrochen');
    log('aufgegeben', { source_id: id, versuche });
    fehlerMelden(new Error('Verarbeitung mehrfach abgebrochen (Absturz oder Speichergrenze?)'), { source_id: id, versuche });
    return archivieren();
  }

  const verlaengern = setInterval(() => {
    db.query('select pgmq.set_vt($1::text, $2::bigint, $3::integer)', [QUEUE, msgId, VT_S]).catch((e) => log('verlaengern_fehlgeschlagen', { fehler: e.message }));
  }, 60_000);
  try {
    await status(id, 'processing');
    const daten = await laden(message.url, Number(quelle.size_bytes));
    if (createHash('sha256').update(daten).digest('hex') !== quelle.content_sha256) {
      throw new Endgueltig('Datei weicht von der geprüften ab');
    }
    const chunks = zerlegen(await lesenImKindprozess(quelle.mime_type, daten));
    if (chunks.length === 0) throw new Endgueltig('Kein Text gefunden (gescanntes PDF?)');
    if (chunks.length > MAX_CHUNKS) throw new Endgueltig(`Zu viel Text (mehr als ${MAX_CHUNKS} Abschnitte)`);
    const vektoren = await embeddings(chunks.map((c) => c.text));
    await chunksErsetzen(quelle, chunks, vektoren);
    await archivieren();
    log('fertig', { source_id: id, chunks: chunks.length });
  } catch (e) {
    // Beim Beenden (SIGTERM) bricht der Kindprozess ab – das ist kein Fehler der Quelle; die Nachricht ist freigegeben
    if (stopp) return;
    // Quelle während der Verarbeitung gelöscht (Chunk-Insert scheitert dann an RLS oder Fremdschlüssel): kein Fehler
    const { rowCount } = await db.query('select 1 from public.sources where id = $1', [id]).catch(() => ({ rowCount: 1 }));
    if (rowCount === 0) {
      log('quelle_geloescht', { msg_id: msgId });
      return archivieren();
    }
    if (e instanceof Endgueltig || versuche >= MAX_VERSUCHE) {
      await status(id, 'failed', e instanceof Endgueltig ? e.message : 'Verarbeitung fehlgeschlagen');
      await archivieren();
      log('fehlgeschlagen', { source_id: id, versuche, fehler: e.message });
      // Endgültig = Problem der Datei (sieht der Nutzer); alles andere ist ein Betriebsfehler
      if (!(e instanceof Endgueltig)) fehlerMelden(e, { source_id: id, versuche });
    } else {
      // Vorübergehend (LLM/Netz): Nachricht kommt nach Ablauf der Sichtbarkeit erneut
      log('neuer_versuch_spaeter', { source_id: id, versuche, fehler: e.message });
    }
  } finally {
    clearInterval(verlaengern);
  }
}

// Präsentation: Abschnitte nur über praesentation_abschnitte (gilt nur für eine Präsentation in Arbeit), Folien vom
// Sprachmodell als strukturierte Ausgabe, nachsichtig bereinigt. Unbrauchbare Antworten scheitern sofort – ein
// zweiter Versuch mit demselben Prompt liefert meist dasselbe. Wird die Präsentation gelöscht, bricht die Anfrage ab
// und Ollama hört auf zu rechnen.
async function praesentieren({ msg_id: msgId, read_ct: versuche, message }) {
  const id = message?.presentation_id;
  const archivieren = () => db.query('select pgmq.archive($1::text, $2::bigint)', [QUEUE_PRAES, msgId]);
  const setzen = (status, e = {}) => db.query(
    `update public.presentations set status = $2, error = $3, titel = $4, folien = $5, quellen = $6, updated_at = now()
     where id = $1 and status in ('pending', 'processing')`,
    [id, status, e.fehler ?? null, e.titel ?? null, JSON.stringify(e.folien ?? []), JSON.stringify(e.quellen ?? [])],
  );
  const { rows } = await db.query('select status from public.presentations where id = $1', [id]);
  // Gelöscht oder schon erledigt (erneute Zustellung nach einem Absturz): nichts zu tun
  if (!rows[0] || ['ready', 'failed'].includes(rows[0].status)) return archivieren();
  if (versuche > MAX_VERSUCHE) {
    await setzen('failed', { fehler: 'Erstellung mehrfach abgebrochen' });
    log('praesentation_aufgegeben', { presentation_id: id, versuche });
    fehlerMelden(new Error('Präsentation mehrfach abgebrochen'), { presentation_id: id, versuche });
    return archivieren();
  }

  const abbruch = new AbortController();
  const zeit = setTimeout(() => abbruch.abort(new Endgueltig('Zeitlimit überschritten')), PRAES_ZEITLIMIT_MS);
  const wache = setInterval(async () => {
    const { rowCount } = await db.query('select 1 from public.presentations where id = $1', [id]).catch(() => ({ rowCount: 1 }));
    if (rowCount === 0) abbruch.abort(new Error('gelöscht'));
  }, 10_000);
  const verlaengern = setInterval(() => {
    db.query('select pgmq.set_vt($1::text, $2::bigint, $3::integer)', [QUEUE_PRAES, msgId, VT_S]).catch((e) => log('verlaengern_fehlgeschlagen', { fehler: e.message }));
  }, 60_000);
  const beginn = Date.now();
  try {
    await setzen('processing');
    const { rows: stichprobe } = await db.query(
      'select source_id, titel, page, content from public.praesentation_abschnitte($1, $2)', [id, MAX_ABSCHNITTE]);
    const abschnitte = auswaehlen(stichprobe);
    if (abschnitte.length === 0) throw new Endgueltig('Keine verarbeiteten Quellen');
    const res = await llmAnfrage('/api/chat', {
      model: CHAT_MODEL,
      messages: promptBauen(abschnitte),
      stream: true,
      think: false,
      format: SCHEMA,
      options: { temperature: 0.2, num_ctx: NUM_CTX, num_predict: NUM_PREDICT },
    }, abbruch.signal);
    if (!res.ok) throw new Error(`LLM: HTTP ${res.status}`);
    const antwort = await streamLesen(res.body);
    if (antwort.doneReason === 'length') throw new Endgueltig('Antwort des Modells zu lang');
    const ergebnis = bereinigen(antwort.inhalt, abschnitte);
    if (!ergebnis) throw new Endgueltig('Das Modell hat keine brauchbare Präsentation geliefert');
    await setzen('ready', ergebnis);
    await archivieren();
    log('praesentation_fertig', { presentation_id: id, folien: ergebnis.folien.length, abschnitte: abschnitte.length, dauer_ms: Date.now() - beginn });
  } catch (e) {
    if (stopp) return;
    const grund = abbruch.signal.aborted ? abbruch.signal.reason : e;
    const { rowCount } = await db.query('select 1 from public.presentations where id = $1', [id]).catch(() => ({ rowCount: 1 }));
    if (rowCount === 0) {
      log('praesentation_geloescht', { msg_id: msgId });
      return archivieren();
    }
    if (grund instanceof Endgueltig || versuche >= MAX_VERSUCHE) {
      await setzen('failed', { fehler: grund instanceof Endgueltig ? grund.message : 'Erstellung fehlgeschlagen' });
      await archivieren();
      log('praesentation_fehlgeschlagen', { presentation_id: id, versuche, fehler: grund.message });
      if (!(grund instanceof Endgueltig)) fehlerMelden(grund, { presentation_id: id, versuche });
    } else {
      log('praesentation_neuer_versuch_spaeter', { presentation_id: id, versuche, fehler: grund.message });
    }
  } finally {
    clearTimeout(zeit);
    clearInterval(wache);
    clearInterval(verlaengern);
  }
}

log('gestartet', { llm: new URL(LLM_BASE_URL).host, modell: EMBED_MODEL, chat_modell: CHAT_MODEL });
while (!stopp) {
  try {
    // Ingest zuerst: Eine neue Quelle soll nicht hinter einer minutenlangen Präsentation warten, wenn es sich
    // vermeiden lässt (läuft eine schon, wartet sie trotzdem – Ausbau: worker_count 2, ADR 0011)
    let queue = QUEUE;
    let { rows } = await db.query('select msg_id, read_ct, message from pgmq.read($1::text, $2::integer, 1)', [queue, VT_S]);
    if (rows.length === 0) {
      queue = QUEUE_PRAES;
      ({ rows } = await db.query('select msg_id, read_ct, message from pgmq.read($1::text, $2::integer, 1)', [queue, VT_S]));
    }
    if (rows.length === 0) {
      await new Promise((r) => setTimeout(r, 1000));
      continue;
    }
    aktuelleNachricht = { queue, id: rows[0].msg_id };
    await (queue === QUEUE ? verarbeiten(rows[0]) : praesentieren(rows[0]));
  } catch (e) {
    log('fehler', { fehler: e.message });
    fehlerMelden(e);
    await new Promise((r) => setTimeout(r, 5000));
  } finally {
    aktuelleNachricht = null;
  }
}
