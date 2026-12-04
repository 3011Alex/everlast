// Ingest-Worker gegen die echte Datenbank (Rolle ingest_worker) und echten Storage, mit Fake-LLM im Testprozess.
// Testdaten legt ein echter Nutzer an; eingereiht wird wie in der Edge Function über enqueue_source.
import { spawn } from 'node:child_process';
import { readFileSync } from 'node:fs';
import { createServer } from 'node:http';
import { afterAll, beforeAll, describe, expect, test } from 'vitest';
import { embed, praesentation } from '../fake-ollama/server.js';
import { admin, db, entfernen, nachrichten, nutzer, pdf, quelle, sha256, url, warten } from './hilfen.js';

const MAX_CHUNKS = 20;
let a;
let worker;
let llm;
let llmAufrufe = 0;
let chatModus = 'ok'; // ok | kaputt | haengt
let workerLog = '';

beforeAll(async () => {
  a = await nutzer('worker');
  // Fake-LLM im Testprozess: Embeddings und (für Präsentationen) Chat mit strukturierter Ausgabe
  llm = createServer(async (req, res) => {
    let body = '';
    for await (const t of req) body += t;
    llmAufrufe++;
    const anfrage = JSON.parse(body);
    if (req.url === '/api/chat') {
      if (chatModus === 'haengt') return; // antwortet nie – der Worker muss selbst abbrechen
      const inhalt = chatModus === 'kaputt' ? 'kein JSON' : JSON.stringify(praesentation(anfrage.messages));
      // Gestreamt wie Ollama (NDJSON), in Stücken über Zeilengrenzen hinweg
      const zeilen = [{ message: { role: 'assistant', content: inhalt }, done: false },
        { message: { role: 'assistant', content: '' }, done: true, done_reason: 'stop' }].map((z) => JSON.stringify(z) + '\n').join('');
      res.writeHead(200, { 'Content-Type': 'application/x-ndjson' });
      for (let i = 0; i < zeilen.length; i += 50) res.write(zeilen.slice(i, i + 50));
      return res.end();
    }
    res.writeHead(200, { 'Content-Type': 'application/json' }).end(JSON.stringify({ embeddings: anfrage.input.map(embed) }));
  }).listen(0, '127.0.0.1');
  await new Promise((r) => llm.once('listening', r));

  worker = spawn(process.execPath, ['../../apps/worker/src/haupt.js'], {
    env: {
      PATH: process.env.PATH,
      PGHOST: '127.0.0.1',
      PGPORT: '54322',
      PGDATABASE: 'postgres',
      PGUSER: 'ingest_worker',
      PGPASSWORD: readFileSync('../../infra/live/local/.runtime/worker-db-passwort', 'utf8').trim(),
      LLM_BASE_URL: `http://127.0.0.1:${llm.address().port}`,
      EMBED_MODEL: 'fake',
      CHAT_MODEL: 'fake',
      // Signierte URLs, die der Test erzeugt, zeigen auf die Host-Adresse der lokalen Supabase
      STORAGE_ORIGIN: url,
      MAX_CHUNKS: String(MAX_CHUNKS),
    },
    stdio: ['ignore', 'pipe', 'pipe'],
  });
  worker.stdout.on('data', (d) => { workerLog += d; });
  worker.stderr.on('data', (d) => { workerLog += d; });
});

afterAll(async () => {
  worker?.kill('SIGTERM');
  llm?.close();
  await entfernen(a);
  await db.end();
});

// Datei als Nutzer speichern, Quelle als Nutzer anlegen, einreihen wie die Edge Function
async function einreihen(daten, { typ = 'text/plain', sha = sha256(daten), link } = {}) {
  const pfad = `${a.id}/${crypto.randomUUID()}-test`;
  const up = await a.client.storage.from('sources').upload(pfad, new Blob([daten], { type: typ }), { contentType: typ });
  if (up.error) throw up.error;
  const { data, error } = await a.client.from('sources').insert({
    notebook_id: a.notebook, title: 'Test', storage_path: pfad, mime_type: typ, size_bytes: daten.length,
  }).select('id').single();
  if (error) throw error;
  const signiert = await a.client.storage.from('sources').createSignedUrl(pfad, 600);
  const rpc = await admin.rpc('enqueue_source', {
    p_source_id: data.id, p_sha256: sha, p_download_url: link ?? signiert.data.signedUrl,
  });
  if (rpc.error) throw rpc.error;
  return data.id;
}

async function ende(id) {
  try {
    return await warten(async () => {
      const q = await quelle(id);
      return ['ready', 'failed'].includes(q?.status) && (await nachrichten(id)).every((m) => m.archiviert) ? q : null;
    });
  } catch (e) {
    throw new Error(`${e.message}\nWorker-Log:\n${workerLog}`);
  }
}

async function praesentationEnde(id) {
  try {
    return await warten(async () => {
      const { rows } = await db.query('select * from public.presentations where id = $1', [id]);
      const offen = await db.query("select 1 from pgmq.q_praesentation where message->>'presentation_id' = $1", [id]);
      return ['ready', 'failed'].includes(rows[0]?.status) && offen.rowCount === 0 ? rows[0] : null;
    });
  } catch (e) {
    throw new Error(`${e.message}\nWorker-Log:\n${workerLog}`);
  }
}

async function chunks(id) {
  const { rows } = await db.query(
    'select chunk_index, page, content, vector_dims(embedding) as dim from public.chunks where source_id = $1 order by chunk_index', [id]);
  return rows;
}

describe('Worker', () => {
  test('Text: Abschnitte mit Embeddings, bereit, Nachricht archiviert', async () => {
    const id = await einreihen(Buffer.from('Der Leuchtturm von Westerhever steht auf einer Warft. '.repeat(40)));
    expect((await ende(id)).status).toBe('ready');
    const c = await chunks(id);
    expect(c.length).toBeGreaterThan(1);
    expect(c.every((x) => x.dim === 1024 && x.page === null)).toBe(true);
    expect(c.map((x) => x.chunk_index)).toEqual(c.map((_, i) => i));
  });

  test('PDF: Seitenzahlen bleiben erhalten (Parser im Kindprozess)', async () => {
    const id = await einreihen(pdf(['Erste Seite ueber Watt', 'Zweite Seite ueber Deiche']), { typ: 'application/pdf' });
    expect((await ende(id)).status).toBe('ready');
    expect((await chunks(id)).map((x) => [x.page, x.content])).toEqual([
      [1, 'Erste Seite ueber Watt'],
      [2, 'Zweite Seite ueber Deiche'],
    ]);
  });

  test('erneute Zustellung (mindestens einmal): dieselben Abschnitte, keine Duplikate', async () => {
    const id = await einreihen(Buffer.from('Idempotenz. '.repeat(200)));
    await ende(id);
    const vorher = await chunks(id);
    const [erste] = await nachrichten(id);
    await db.query('select pgmq.send($1, $2::jsonb)', ['ingest', JSON.stringify(erste.message)]);
    await warten(async () => (await nachrichten(id)).length === 2 && (await nachrichten(id)).every((m) => m.archiviert));
    expect(await chunks(id)).toEqual(vorher);
    expect((await quelle(id)).status).toBe('ready');
  });

  test('Datei weicht von der geprüften Prüfsumme ab: failed', async () => {
    const id = await einreihen(Buffer.from('echt'), { sha: sha256('etwas anderes') });
    expect(await ende(id)).toMatchObject({ status: 'failed', error: 'Datei weicht von der geprüften ab' });
    expect(await chunks(id)).toEqual([]);
  });

  test('fremde Download-Adresse (SSRF): failed, ohne Abruf', async () => {
    const id = await einreihen(Buffer.from('x'), { link: 'http://169.254.169.254/storage/v1/object/sign/sources/x' });
    expect(await ende(id)).toMatchObject({ status: 'failed', error: 'Unerlaubte Download-Adresse' });
  });

  test('zu viel Text: failed mit Grenze, ohne LLM-Aufrufe', async () => {
    const vorher = llmAufrufe;
    const id = await einreihen(Buffer.from('Viel Text. '.repeat(3000)));
    expect(await ende(id)).toMatchObject({ status: 'failed', error: `Zu viel Text (mehr als ${MAX_CHUNKS} Abschnitte)` });
    expect(llmAufrufe).toBe(vorher);
  });

  test('kaputtes PDF: failed („nicht lesbar“), Worker läuft weiter', async () => {
    const id = await einreihen(Buffer.from('%PDF-1.4\nkein echtes PDF'), { typ: 'application/pdf' });
    expect(await ende(id)).toMatchObject({ status: 'failed', error: 'Dokument nicht lesbar' });
    const danach = await einreihen(Buffer.from('Weiter geht es.'));
    expect((await ende(danach)).status).toBe('ready');
  });

  test('PDF ohne Text (z. B. Scan): failed mit Hinweis', async () => {
    const id = await einreihen(pdf(['']), { typ: 'application/pdf' });
    expect(await ende(id)).toMatchObject({ status: 'failed', error: 'Kein Text gefunden (gescanntes PDF?)' });
  });

  test('zu oft gelesen (Absturz beim Verarbeiten): failed statt Endlosschleife', async () => {
    // Quelle ohne Nachricht anlegen und eine Nachricht einschleusen, die schon dreimal gelesen wurde
    const id = await einreihen(Buffer.from('Absturz'), { link: 'http://127.0.0.1:1/storage/v1/object/sign/sources/x' });
    await ende(id);
    await db.query("update public.sources set status = 'pending', error = null where id = $1", [id]);
    const [erste] = await nachrichten(id);
    // Mit 2 s Verzögerung einreihen, damit der Worker sie erst nach dem Hochsetzen von read_ct sieht
    const { rows } = await db.query('select pgmq.send($1, $2::jsonb, 2) as id', ['ingest', JSON.stringify(erste.message)]);
    await db.query('update pgmq.q_ingest set read_ct = 3 where msg_id = $1', [rows[0].id]);
    await warten(async () => (await nachrichten(id)).every((m) => m.archiviert));
    expect(await quelle(id)).toMatchObject({ status: 'failed', error: 'Verarbeitung mehrfach abgebrochen' });
  });
});

describe('Präsentation', () => {
  let quellId;
  beforeAll(async () => {
    quellId = await einreihen(Buffer.from('Ebbe und Flut wechseln zweimal am Tag. Das Watt fällt dabei trocken.'));
    expect((await ende(quellId)).status).toBe('ready');
  });
  // Wie die App: fertige oder gescheiterte löschen, neu anlegen (der Trigger reiht ein)
  const anfordern = async () => {
    await a.client.from('presentations').delete().eq('notebook_id', a.notebook).in('status', ['ready', 'failed']);
    const { data, error } = await a.client.from('presentations').insert({ notebook_id: a.notebook }).select('id').single();
    if (error) throw error;
    return data.id;
  };

  test('Folien mit aufgelösten Quellen und Auszug, Nachricht archiviert', async () => {
    chatModus = 'ok';
    const p = await praesentationEnde(await anfordern());
    expect(p.status).toBe('ready');
    expect(p.folien.map((f) => f.titel)).toEqual(['Einstieg', 'Kern', 'Fazit']);
    // Das Fake-LLM zitiert Quelle [1] mit dem Anfang ihres Abschnitts
    expect(p.quellen).toHaveLength(1);
    expect(p.quellen[0]).toMatchObject({ n: 1, titel: 'Test' });
    expect(p.quellen[0].auszug.startsWith(p.folien[0].punkte[0].text.slice(0, 40))).toBe(true);
    const { rows } = await db.query('select notebook_id from public.sources where id = $1', [p.quellen[0].source_id]);
    expect(rows[0].notebook_id).toBe(a.notebook);
  });

  test('neu erstellen ersetzt die fertige Präsentation', async () => {
    const id = await anfordern();
    await praesentationEnde(id);
    const { rows } = await db.query('select id from public.presentations where notebook_id = $1', [a.notebook]);
    expect(rows.map((r) => r.id)).toEqual([id]);
  });

  test('unbrauchbare Antwort des Modells: sofort failed, kein zweiter Versuch', async () => {
    chatModus = 'kaputt';
    const vorher = llmAufrufe;
    const p = await praesentationEnde(await anfordern());
    expect(p).toMatchObject({ status: 'failed', error: 'Das Modell hat keine brauchbare Präsentation geliefert' });
    expect(llmAufrufe - vorher).toBe(1);
    chatModus = 'ok';
  });

  test('während der Erstellung gelöscht: Worker bricht ab und archiviert', async () => {
    chatModus = 'haengt';
    const id = await anfordern();
    await warten(async () => (await db.query("select 1 from public.presentations where id = $1 and status = 'processing'", [id])).rowCount);
    const { error } = await a.client.from('presentations').delete().eq('id', id);
    expect(error).toBeNull();
    await warten(async () => (await db.query("select 1 from pgmq.a_praesentation where message->>'presentation_id' = $1", [id])).rowCount, 30_000);
    chatModus = 'ok';
    // Der Worker ist danach frei für die nächste
    expect((await praesentationEnde(await anfordern())).status).toBe('ready');
  });

  test('erneute Zustellung einer fertigen Präsentation: nur archivieren, nicht neu erzeugen', async () => {
    const id = await anfordern();
    await praesentationEnde(id);
    const vorher = llmAufrufe;
    await db.query('select pgmq.send($1, $2::jsonb)', ['praesentation', JSON.stringify({ presentation_id: id })]);
    await warten(async () => (await db.query("select 1 from pgmq.q_praesentation where message->>'presentation_id' = $1", [id])).rowCount === 0);
    expect(llmAufrufe).toBe(vorher);
  });
});
