// Zugriffstests mit ECHTEN Nutzer-Tokens gegen die lokale Supabase-API (PostgREST + Storage).
// Kein Admin-Zugang für die Prüfungen: Der Service-Key wird nur zum Anlegen von Testnutzern, für Testdaten,
// die ein Nutzer selbst nicht anlegen darf (Chunks schreibt nur der Worker), und für Gegenproben benutzt.
import { createClient } from '@supabase/supabase-js';
import { randomUUID } from 'node:crypto';
import { afterAll, beforeAll, describe, expect, test } from 'vitest';

const url = process.env.SUPABASE_URL;
const publishableKey = process.env.SUPABASE_PUBLISHABLE_KEY;
const secretKey = process.env.SUPABASE_SECRET_KEY;
if (!url || !publishableKey || !secretKey) {
  throw new Error('SUPABASE_URL, SUPABASE_PUBLISHABLE_KEY und SUPABASE_SECRET_KEY setzen (siehe Makefile: test-db)');
}

const opts = { auth: { persistSession: false, autoRefreshToken: false } };
const admin = createClient(url, secretKey, opts);
const anon = createClient(url, publishableKey, opts);

async function nutzer(name) {
  const email = `${name}-${randomUUID()}@test.local`;
  const password = randomUUID();
  const { data, error } = await admin.auth.admin.createUser({ email, password, email_confirm: true });
  if (error) throw error;
  const client = createClient(url, publishableKey, opts);
  const { error: loginError } = await client.auth.signInWithPassword({ email, password });
  if (loginError) throw loginError;
  return { id: data.user.id, client };
}

const vektor = (wert) => `[${Array(1024).fill(wert).join(',')}]`;
const pdf = () => new Blob(['%PDF-1.4\n%Test\n'], { type: 'application/pdf' });
const sha = 'a'.repeat(64);

// Abgelehnt durch Rechte/RLS – nicht durch irgendeinen anderen Fehler
const RLS = '42501';
function storageVerweigert(error) {
  expect(error, 'Storage hätte ablehnen müssen').not.toBeNull();
  const status = String(error.statusCode ?? error.status ?? '');
  expect(['400', '403', '404'].includes(status) || /row-level security|not found|unauthorized/i.test(error.message),
    `unerwarteter Storage-Fehler: ${status} ${error.message}`).toBe(true);
}

let a; // Nutzerin A mit Notebook, Quelle, Chunk, Nachricht
let b; // Nutzer B, Angreifer
let notebookA;
let sourceA;
let zweitePfadA; // hochgeladen, aber noch ohne Quelle – für Negativtests, die NUR an einer Regel scheitern sollen
let pfadB;
const dateien = [];

beforeAll(async () => {
  a = await nutzer('a');
  b = await nutzer('b');

  const nb = await a.client.from('notebooks').insert({ title: 'A privat' }).select().single();
  expect(nb.error).toBeNull();
  notebookA = nb.data;

  const pfad = `${a.id}/${randomUUID()}.pdf`;
  zweitePfadA = `${a.id}/${randomUUID()}.pdf`;
  pfadB = `${b.id}/${randomUUID()}.pdf`;
  for (const [client, p] of [[a.client, pfad], [a.client, zweitePfadA], [b.client, pfadB]]) {
    const up = await client.storage.from('sources').upload(p, pdf());
    expect(up.error).toBeNull();
    dateien.push(p);
  }

  const src = await a.client.from('sources').insert({
    notebook_id: notebookA.id, title: 'Quelle A', storage_path: pfad, mime_type: 'application/pdf', size_bytes: 16,
  }).select().single();
  expect(src.error).toBeNull();
  sourceA = src.data;

  const msg = await a.client.from('messages').insert({ notebook_id: notebookA.id, role: 'user', content: 'Frage von A' });
  expect(msg.error).toBeNull();

  // Chunk wie vom Worker geschrieben (Service-Key nur fürs Testdaten-Setup)
  const ch = await admin.from('chunks').insert({
    source_id: sourceA.id, notebook_id: notebookA.id, owner_id: a.id, chunk_index: 0, page: 1,
    content: 'Geheimer Inhalt von A', embedding: vektor(0.1),
  });
  expect(ch.error).toBeNull();
});

// Testnutzer samt Daten wieder entfernen (Notebooks, Quellen usw. hängen per ON DELETE CASCADE am Nutzer)
afterAll(async () => {
  if (dateien.length) await admin.storage.from('sources').remove(dateien);
  for (const n of [a, b]) if (n) await admin.auth.admin.deleteUser(n.id);
});

describe('anonym (ohne Login)', () => {
  test('liest keine Tabelle', async () => {
    for (const tabelle of ['notebooks', 'sources', 'chunks', 'messages']) {
      const { error } = await anon.from(tabelle).select('*');
      expect(error?.code, tabelle).toBe(RLS);
    }
  });
  test('kann die Vektorsuche nicht aufrufen', async () => {
    const { error } = await anon.rpc('match_chunks', { p_notebook_id: notebookA.id, p_embedding: vektor(0.1) });
    expect(error?.code).toBe(RLS);
  });
  test('kann nichts hochladen und nichts lesen', async () => {
    storageVerweigert((await anon.storage.from('sources').upload(`${a.id}/anon.pdf`, pdf())).error);
    storageVerweigert((await anon.storage.from('sources').download(sourceA.storage_path)).error);
  });
});

describe('Nutzerin A sieht ihre eigenen Daten (Gegenprobe)', () => {
  test('Notebook, Quelle, Chunk und Nachricht', async () => {
    expect((await a.client.from('notebooks').select('id')).data).toHaveLength(1);
    expect((await a.client.from('sources').select('id')).data).toHaveLength(1);
    expect((await a.client.from('chunks').select('content')).data[0].content).toBe('Geheimer Inhalt von A');
    expect((await a.client.from('messages').select('content')).data[0].content).toBe('Frage von A');
  });
  test('eigene Datei herunterladen und Ordner auflisten', async () => {
    const dl = await a.client.storage.from('sources').download(sourceA.storage_path);
    expect(dl.error).toBeNull();
    expect(await dl.data.text()).toContain('%PDF');
    const ls = await a.client.storage.from('sources').list(a.id);
    expect(ls.error).toBeNull();
    expect(ls.data.length).toBeGreaterThanOrEqual(2);
  });
  test('Vektorsuche im eigenen Notebook liefert Treffer', async () => {
    const { data, error } = await a.client.rpc('match_chunks', { p_notebook_id: notebookA.id, p_embedding: vektor(0.1) });
    expect(error).toBeNull();
    expect(data).toHaveLength(1);
  });
});

describe('Nutzer B kommt nicht an die Daten von A', () => {
  test('liest weder Notebook, Quelle, Chunk noch Nachricht', async () => {
    for (const tabelle of ['notebooks', 'sources', 'chunks', 'messages']) {
      const { data, error } = await b.client.from(tabelle).select('*');
      expect(error, tabelle).toBeNull();
      expect(data, tabelle).toHaveLength(0);
    }
  });
  test('Vektorsuche mit fremder notebook_id liefert nichts', async () => {
    const { data, error } = await b.client.rpc('match_chunks', { p_notebook_id: notebookA.id, p_embedding: vektor(0.1) });
    expect(error).toBeNull();
    expect(data).toHaveLength(0);
  });
  test('kann Notebook und Quelle von A weder ändern noch löschen', async () => {
    await b.client.from('notebooks').update({ title: 'übernommen' }).eq('id', notebookA.id);
    await b.client.from('notebooks').delete().eq('id', notebookA.id);
    await b.client.from('sources').delete().eq('id', sourceA.id);
    expect((await admin.from('notebooks').select('title').eq('id', notebookA.id).single()).data.title).toBe('A privat');
    expect((await admin.from('sources').select('id').eq('id', sourceA.id)).data).toHaveLength(1);
  });
  test('kann keine Quelle in das Notebook von A schreiben – auch nicht mit eigener Datei', async () => {
    const { error } = await b.client.from('sources').insert({
      notebook_id: notebookA.id, title: 'eingeschleust', storage_path: pfadB, mime_type: 'application/pdf', size_bytes: 16,
    });
    expect(error?.code).toBe(RLS);
  });
  test('kann keine Nachricht in das Notebook von A schreiben', async () => {
    const { error } = await b.client.from('messages').insert({ notebook_id: notebookA.id, role: 'user', content: 'hallo' });
    expect(error?.code).toBe(RLS);
  });
  test('kann die Datei von A weder lesen, auflisten noch löschen', async () => {
    storageVerweigert((await b.client.storage.from('sources').download(sourceA.storage_path)).error);
    expect((await b.client.storage.from('sources').list(a.id)).data ?? []).toHaveLength(0);
    await b.client.storage.from('sources').remove([sourceA.storage_path]);
    expect((await admin.storage.from('sources').download(sourceA.storage_path)).error).toBeNull();
  });
  test('kann nicht in den Storage-Ordner von A hochladen', async () => {
    storageVerweigert((await b.client.storage.from('sources').upload(`${a.id}/untergeschoben.pdf`, pdf())).error);
  });
});

describe('A kann sich keine Rechte erschleichen', () => {
  test('Notebook nicht im Namen von B anlegen', async () => {
    const { error } = await a.client.from('notebooks').insert({ title: 'x', owner_id: b.id });
    expect(error?.code).toBe(RLS);
  });
  test('Besitzer eines Notebooks nicht ändern', async () => {
    const { error } = await a.client.from('notebooks').update({ owner_id: b.id }).eq('id', notebookA.id);
    expect(error?.code).toBe(RLS);
  });
  test('Quelle nicht auf die Datei von B zeigen lassen', async () => {
    const { error } = await a.client.from('sources').insert({
      notebook_id: notebookA.id, title: 'x', storage_path: pfadB, mime_type: 'application/pdf', size_bytes: 16,
    });
    expect(error?.code).toBe(RLS);
  });
  test('Pfad-Traversal in den Ordner von B wird abgewiesen', async () => {
    for (const p of [`${a.id}/../${pfadB}`, `${a.id}/%2e%2e/${pfadB}`, `${a.id}/sub/../../${pfadB}`]) {
      const { error } = await a.client.from('sources').insert({
        notebook_id: notebookA.id, title: 'x', storage_path: p, mime_type: 'application/pdf', size_bytes: 16,
      });
      expect(['23514', RLS], p).toContain(error?.code); // CHECK-Constraint oder Policy
    }
  });
  test('Quelle nicht ohne hochgeladene Datei anlegen', async () => {
    const { error } = await a.client.from('sources').insert({
      notebook_id: notebookA.id, title: 'x', storage_path: `${a.id}/gibt-es-nicht.pdf`, mime_type: 'application/pdf',
      size_bytes: 16,
    });
    expect(error?.code).toBe(RLS);
  });
  test('Quelle nicht gleich als "ready" anlegen', async () => {
    const { error } = await a.client.from('sources').insert({
      notebook_id: notebookA.id, title: 'x', storage_path: zweitePfadA, mime_type: 'application/pdf', size_bytes: 16,
      status: 'ready',
    });
    expect(error?.code).toBe(RLS);
  });
  test('Prüfsumme nicht selbst setzen (die setzt nur die Edge Function beim Einreihen)', async () => {
    const { error } = await a.client.from('sources').insert({
      notebook_id: notebookA.id, title: 'x', storage_path: zweitePfadA, mime_type: 'application/pdf', size_bytes: 16,
      content_sha256: sha,
    });
    expect(error?.code).toBe(RLS);
  });
  test('Status der eigenen Quelle nicht selbst setzen', async () => {
    const { error } = await a.client.from('sources').update({ status: 'ready' }).eq('id', sourceA.id);
    expect(error?.code).toBe(RLS);
  });
  test('keine Chunks schreiben (nur der Worker darf das)', async () => {
    const { error } = await a.client.from('chunks').insert({
      source_id: sourceA.id, notebook_id: notebookA.id, owner_id: a.id, chunk_index: 99, content: 'x', embedding: vektor(0.2),
    });
    expect(error?.code).toBe(RLS);
  });
  test('nichts selbst in die Ingest-Queue einreihen', async () => {
    const { error } = await a.client.rpc('enqueue_source', {
      p_source_id: sourceA.id, p_sha256: sha, p_download_url: 'http://x',
    });
    expect(error?.code).toBe(RLS);
  });
  test('hochgeladene Datei nicht überschreiben', async () => {
    storageVerweigert((await a.client.storage.from('sources').upload(sourceA.storage_path, pdf(), { upsert: true })).error);
  });
  // Positivkontrolle: Mit derselben Datei und korrekten Werten klappt es – die Negativtests oben sind also
  // jeweils nur an der einen geprüften Regel gescheitert.
  test('Gegenprobe: gültige zweite Quelle anlegen funktioniert', async () => {
    const { error } = await a.client.from('sources').insert({
      notebook_id: notebookA.id, title: 'zweite', storage_path: zweitePfadA, mime_type: 'application/pdf', size_bytes: 16,
    });
    expect(error).toBeNull();
  });
});

// Präsentationen: anfordern per insert (nur notebook_id; RLS prüft Besitz und verarbeitete Quelle), einreihen per
// Trigger, lesen und löschen nur die eigenen, Ergebnis schreiben nur der Worker
describe('Präsentationen', () => {
  let praesA;
  beforeAll(async () => {
    // Fertige Präsentation von A wie vom Worker geschrieben (Service-Key nur fürs Testdaten-Setup)
    const p = await admin.from('presentations').insert({
      notebook_id: notebookA.id, owner_id: a.id, status: 'ready', titel: 'Geheim', folien: [], quellen: [],
    }).select().single();
    expect(p.error).toBeNull();
    praesA = p.data;
  });

  test('anonym: weder anfordern noch lesen', async () => {
    expect((await anon.from('presentations').insert({ notebook_id: notebookA.id })).error).not.toBeNull();
    expect((await anon.from('presentations').select()).data ?? []).toEqual([]);
  });
  test('B liest und löscht die Präsentation von A nicht', async () => {
    expect((await b.client.from('presentations').select().eq('id', praesA.id)).data).toEqual([]);
    await b.client.from('presentations').delete().eq('id', praesA.id);
    expect((await admin.from('presentations').select('id').eq('id', praesA.id)).data).toHaveLength(1);
  });
  test('B fordert keine Präsentation für das Notebook von A an', async () => {
    const { error } = await b.client.from('presentations').insert({ notebook_id: notebookA.id });
    expect(error?.code).toBe(RLS);
  });
  test('A setzt weder Status, Besitzer noch Inhalt selbst', async () => {
    for (const felder of [{ status: 'ready' }, { owner_id: b.id }, { titel: 'gefälscht' }, { folien: [] }]) {
      const { error } = await a.client.from('presentations').insert({ notebook_id: notebookA.id, ...felder });
      expect(error?.code, JSON.stringify(felder)).toBe(RLS);
    }
    const upd = await a.client.from('presentations').update({ titel: 'gefälscht' }).eq('id', praesA.id);
    expect(upd.error?.code).toBe(RLS);
  });
  test('ohne verarbeitete Quelle keine Anforderung', async () => {
    await a.client.from('presentations').delete().eq('id', praesA.id);
    const { error } = await a.client.from('presentations').insert({ notebook_id: notebookA.id });
    expect(error?.code).toBe(RLS);
  });
  test('Gegenprobe: mit verarbeiteter Quelle klappt es; gleichzeitig höchstens eine', async () => {
    const q = await admin.from('sources').update({ status: 'ready', content_sha256: sha }).eq('id', sourceA.id);
    expect(q.error).toBeNull();
    // Zweites Notebook vorab: Die dritte Anforderung folgt dann ohne Pause (ein laufender Worker könnte die erste
    // sonst schon fertigstellen)
    const nb2 = await a.client.from('notebooks').insert({ title: 'A zweites' }).select().single();
    expect(nb2.error).toBeNull();
    const q2 = await admin.from('sources').insert({
      notebook_id: nb2.data.id, owner_id: a.id, title: 'Quelle A2', storage_path: `${a.id}/${randomUUID()}.pdf`,
      mime_type: 'application/pdf', size_bytes: 16, status: 'ready', content_sha256: sha,
    });
    expect(q2.error).toBeNull();
    const zwei = await Promise.all([1, 2].map(() =>
      a.client.from('presentations').insert({ notebook_id: notebookA.id }).select('id, status, owner_id').single()));
    // Je Nutzer höchstens eine laufende – auch in einem anderen Notebook (partieller Unique-Index auf owner_id)
    const dritte = await a.client.from('presentations').insert({ notebook_id: nb2.data.id });
    expect(dritte.error?.code).toBe('23505');
    const gut = zwei.filter((r) => r.error === null);
    expect(gut).toHaveLength(1);
    expect(gut[0].data).toMatchObject({ status: 'pending', owner_id: a.id });
    expect(zwei.find((r) => r.error)?.error.code).toBe('23505');
    // A darf die laufende löschen (ein Worker bricht dann ab)
    const { data } = await a.client.from('presentations').delete().eq('notebook_id', notebookA.id).select('id');
    expect(data.map((r) => r.id)).toEqual([gut[0].data.id]);
  });
});
