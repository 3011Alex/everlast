// Edge Function register-source mit ECHTEN Nutzer-Tokens: Prüfung, Speicherung, Einreihen, Aufräumen, Retry.
import { afterAll, beforeAll, describe, expect, test } from 'vitest';
import { admin, db, entfernen, nachrichten, nutzer, pdf, publishableKey, quelle, sha256, url } from './hilfen.js';

const FUNKTION = `${url}/functions/v1/register-source`;
let a;
let b;

beforeAll(async () => {
  a = await nutzer('a');
  b = await nutzer('b');
});
afterAll(async () => {
  await entfernen(a, b);
  await db.end();
});

function hochladen(wer, daten, name, notebook = wer.notebook) {
  const form = new FormData();
  form.append('datei', new Blob([daten]), name);
  return fetch(`${FUNKTION}?notebook_id=${notebook}`, {
    method: 'POST',
    headers: { Authorization: `Bearer ${wer.token}`, apikey: publishableKey },
    body: form,
  });
}

const erneut = (wer, id) => fetch(FUNKTION, {
  method: 'POST',
  headers: { Authorization: `Bearer ${wer.token}`, apikey: publishableKey, 'Content-Type': 'application/json' },
  body: JSON.stringify({ source_id: id }),
});

async function dateienVon(wer) {
  const { data } = await admin.storage.from('sources').list(wer.id);
  return data ?? [];
}

describe('register-source', () => {
  test('ohne angemeldeten Nutzer: 401', async () => {
    const res = await fetch(`${FUNKTION}?notebook_id=${a.notebook}`, {
      method: 'POST',
      headers: { Authorization: `Bearer ${publishableKey}`, apikey: publishableKey },
      body: new FormData(),
    });
    expect(res.status).toBe(401);
  });

  test('Textdatei: gespeichert, Quelle mit Prüfsumme, genau eine Nachricht mit signierter URL', async () => {
    const daten = Buffer.from('Ein kurzer Testtext.\n');
    const res = await hochladen(a, daten, 'notiz.md');
    expect(res.status).toBe(201);
    const { id } = await res.json();
    const q = await quelle(id);
    expect(q).toMatchObject({ owner_id: a.id, notebook_id: a.notebook, mime_type: 'text/markdown', size_bytes: '21' });
    expect(q.content_sha256).toBe(sha256(daten));
    expect(q.storage_path).toMatch(new RegExp(`^${a.id}/[0-9a-f-]{36}-notiz\\.md$`));
    const msgs = await nachrichten(id);
    expect(msgs).toHaveLength(1);
    expect(msgs[0].message.url).toMatch(/\/storage\/v1\/object\/sign\/sources\//);
  });

  test('Typ kommt aus dem Inhalt: PDF mit .txt-Endung wird als PDF gespeichert', async () => {
    const res = await hochladen(a, pdf(['Hallo']), 'tarnung.txt');
    expect(res.status).toBe(201);
    expect((await quelle((await res.json()).id)).mime_type).toBe('application/pdf');
  });

  test('Binärdatei: 415, nichts gespeichert', async () => {
    const vorher = (await dateienVon(a)).length;
    const res = await hochladen(a, Buffer.from([0x4d, 0x5a, 0x00, 0x01]), 'programm.pdf');
    expect(res.status).toBe(415);
    expect((await dateienVon(a)).length).toBe(vorher);
  });

  test('fremdes Notebook: 403, Datei wieder entfernt, keine Quelle', async () => {
    const vorher = (await dateienVon(a)).length;
    const res = await hochladen(a, Buffer.from('fremd'), 'x.txt', b.notebook);
    expect(res.status).toBe(403);
    expect((await dateienVon(a)).length).toBe(vorher);
    const { rows } = await db.query('select count(*)::int as n from public.sources where notebook_id = $1', [b.notebook]);
    expect(rows[0].n).toBe(0);
  });

  test('ungültige notebook_id: 400', async () => {
    expect((await hochladen(a, Buffer.from('x'), 'x.txt', 'kein-uuid')).status).toBe(400);
  });

  test('zu groß: 413', async () => {
    const res = await hochladen(a, Buffer.alloc(20 * 1024 * 1024 + 1, 'a'), 'gross.txt');
    expect(res.status).toBe(413);
  });

  // Ohne Content-Length (chunked) darf die Grenze nicht umgehbar sein. Kong puffert den Body und reicht ihn mit
  // Länge weiter; die 411-Prüfung der Function greift erst ohne puffernden Gateway davor.
  test.each([
    ['Upload', 'multipart/form-data; boundary=x', 22 * 1024 * 1024],
    ['Retry', 'application/json', 8 * 1024],
  ])('%s zu groß und ohne Content-Length (chunked): 413', async (_, typ, groesse) => {
    const strom = new ReadableStream({
      start(c) { c.enqueue(new Uint8Array(groesse).fill(0x61)); c.close(); },
    });
    const res = await fetch(`${FUNKTION}?notebook_id=${a.notebook}`, {
      method: 'POST',
      headers: { Authorization: `Bearer ${a.token}`, apikey: publishableKey, 'Content-Type': typ },
      body: strom,
      duplex: 'half',
    });
    expect(res.status).toBe(413);
  });

  test('kaputter Multipart-Body: 400', async () => {
    const res = await fetch(`${FUNKTION}?notebook_id=${a.notebook}`, {
      method: 'POST',
      headers: { Authorization: `Bearer ${a.token}`, apikey: publishableKey, 'Content-Type': 'multipart/form-data; boundary=x' },
      body: 'kein multipart',
    });
    expect(res.status).toBe(400);
  });

  test('Retry-Anfrage zu groß: 413', async () => {
    const res = await fetch(FUNKTION, {
      method: 'POST',
      headers: { Authorization: `Bearer ${a.token}`, apikey: publishableKey, 'Content-Type': 'application/json' },
      body: JSON.stringify({ source_id: 'x'.repeat(5000) }),
    });
    expect(res.status).toBe(413);
  });

  describe('Retry', () => {
    let id;
    beforeAll(async () => {
      const res = await hochladen(a, Buffer.from('Retry-Test'), 'retry.txt');
      id = (await res.json()).id;
    });

    test('nur für fehlgeschlagene Quellen', async () => {
      // Ein laufender Worker (lokaler Stack) kann die Quelle schon verarbeitet haben – nie aber auf failed
      expect((await erneut(a, id)).status).toBe(409);
    });

    test('fehlgeschlagen → wieder eingereiht, Prüfsumme bleibt', async () => {
      await db.query("update public.sources set status = 'failed', error = 'Test' where id = $1", [id]);
      const sha = (await quelle(id)).content_sha256;
      const res = await erneut(a, id);
      expect(res.status).toBe(200);
      const q = await quelle(id);
      expect(q.status).not.toBe('failed');
      expect(q.content_sha256).toBe(sha);
      expect(await nachrichten(id)).toHaveLength(2);
    });

    test('fremde Quelle: 404', async () => {
      await db.query("update public.sources set status = 'failed' where id = $1", [id]);
      expect((await erneut(b, id)).status).toBe(404);
    });

    test('Datei getauscht: 409, nicht eingereiht', async () => {
      const pfad = (await quelle(id)).storage_path;
      await a.client.storage.from('sources').remove([pfad]);
      await a.client.storage.from('sources').upload(pfad, new Blob(['anderer Inhalt'], { type: 'text/plain' }), { contentType: 'text/plain' });
      const vorher = (await nachrichten(id)).length;
      expect((await erneut(a, id)).status).toBe(409);
      expect((await quelle(id)).status).toBe('failed');
      expect(await nachrichten(id)).toHaveLength(vorher);
    });
  });
});
