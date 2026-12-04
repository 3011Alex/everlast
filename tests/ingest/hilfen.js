// Gemeinsame Hilfen der Ingest-Tests: echte Nutzer (Tokens), Admin-Zugang zur Datenbank für Gegenproben.
import { createClient } from '@supabase/supabase-js';
import { createHash, randomUUID } from 'node:crypto';
import pg from 'pg';

export const url = process.env.SUPABASE_URL;
const publishableKey = process.env.SUPABASE_PUBLISHABLE_KEY;
const secretKey = process.env.SUPABASE_SECRET_KEY;
if (!url || !publishableKey || !secretKey || !process.env.SUPABASE_DB_URL) {
  throw new Error('SUPABASE_URL, SUPABASE_PUBLISHABLE_KEY, SUPABASE_SECRET_KEY, SUPABASE_DB_URL setzen (make test-ingest)');
}
export { publishableKey };

const opts = { auth: { persistSession: false, autoRefreshToken: false } };
export const admin = createClient(url, secretKey, opts);
// Nur für Gegenproben und Testaufbau (Queue lesen, Status setzen) – nie für die geprüften Aktionen selbst
export const db = new pg.Pool({ connectionString: process.env.SUPABASE_DB_URL, max: 2 });

export async function nutzer(name) {
  const email = `${name}-${randomUUID()}@test.local`;
  const password = randomUUID();
  const { data, error } = await admin.auth.admin.createUser({ email, password, email_confirm: true });
  if (error) throw error;
  const client = createClient(url, publishableKey, opts);
  const { data: login, error: loginError } = await client.auth.signInWithPassword({ email, password });
  if (loginError) throw loginError;
  const { data: nb, error: nbError } = await client.from('notebooks').insert({ title: `Test ${name}` }).select('id').single();
  if (nbError) throw nbError;
  return { id: data.user.id, client, token: login.session.access_token, notebook: nb.id };
}

export async function entfernen(...liste) {
  for (const n of liste) {
    const { data } = await admin.storage.from('sources').list(n.id);
    if (data?.length) await admin.storage.from('sources').remove(data.map((o) => `${n.id}/${o.name}`));
    await admin.auth.admin.deleteUser(n.id);
  }
}

export const sha256 = (daten) => createHash('sha256').update(daten).digest('hex');

export async function quelle(id) {
  const { rows } = await db.query('select * from public.sources where id = $1', [id]);
  return rows[0];
}

// Nachrichten zur Quelle – in der Queue oder (schon verarbeitet) im Archiv
export async function nachrichten(id) {
  const { rows } = await db.query(
    `select msg_id, read_ct, message, false as archiviert from pgmq.q_ingest where message->>'source_id' = $1
     union all
     select msg_id, read_ct, message, true from pgmq.a_ingest where message->>'source_id' = $1`, [id]);
  return rows;
}

export async function warten(bedingung, ms = 30_000) {
  const ende = Date.now() + ms;
  for (;;) {
    const wert = await bedingung();
    if (wert) return wert;
    if (Date.now() > ende) throw new Error('Zeitüberschreitung beim Warten');
    await new Promise((r) => setTimeout(r, 200));
  }
}

// Minimales, gültiges PDF mit einer Textzeile je Seite (nur ASCII)
export function pdf(seiten) {
  const objekte = [
    '<< /Type /Catalog /Pages 2 0 R >>',
    `<< /Type /Pages /Kids [${seiten.map((_, i) => `${4 + i * 2} 0 R`).join(' ')}] /Count ${seiten.length} >>`,
    '<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>',
  ];
  seiten.forEach((text, i) => {
    const inhalt = text ? `BT /F1 12 Tf 72 720 Td (${text}) Tj ET` : '';
    objekte.push(`<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Resources << /Font << /F1 3 0 R >> >> /Contents ${5 + i * 2} 0 R >>`);
    objekte.push(`<< /Length ${inhalt.length} >>\nstream\n${inhalt}\nendstream`);
  });
  let aus = '%PDF-1.4\n';
  const versatz = objekte.map((o, i) => {
    const pos = aus.length;
    aus += `${i + 1} 0 obj\n${o}\nendobj\n`;
    return pos;
  });
  const xref = aus.length;
  aus += `xref\n0 ${objekte.length + 1}\n0000000000 65535 f \n`;
  aus += versatz.map((p) => `${String(p).padStart(10, '0')} 00000 n \n`).join('');
  aus += `trailer\n<< /Size ${objekte.length + 1} /Root 1 0 R >>\nstartxref\n${xref}\n%%EOF\n`;
  return Buffer.from(aus, 'latin1');
}
