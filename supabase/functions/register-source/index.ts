// Edge Function register-source: neue Quelle prüfen, speichern und zur Verarbeitung einreihen – oder eine
// fehlgeschlagene Quelle erneut einreihen. Alle Prüfungen liegen HIER (die Function ist auch direkt aufrufbar).
//
//   POST ?notebook_id=<uuid>  multipart/form-data: datei, titel (optional)   → 201 {id}
//   POST  application/json {"source_id": "<uuid>"}                           → 200 {id}  (Retry)
//
// Alles, was der Nutzer selbst darf, läuft mit SEINEM Token (RLS prüft Notebook- und Dateibesitz). Der Secret Key
// wird nur für das Einreihen gebraucht (enqueue_source / requeue_source, nur service_role).
import { createClient, type SupabaseClient } from '@supabase/supabase-js';
import { erkenneTyp, MAX_BYTES, sha256, speicherPfad, titel, UUID } from './pruefung.ts';

const URL_SUPABASE = Deno.env.get('SUPABASE_URL')!;
// Lokal und in der Cloud stehen die neuen Schlüssel als JSON {"default": "..."} bereit; Fallback: alte JWT-Schlüssel
const schluessel = (json: string, alt: string) =>
  JSON.parse(Deno.env.get(json) ?? '{}').default ?? Deno.env.get(alt);
const PUBLISHABLE = schluessel('SUPABASE_PUBLISHABLE_KEYS', 'SUPABASE_ANON_KEY');
const SECRET = schluessel('SUPABASE_SECRET_KEYS', 'SUPABASE_SERVICE_ROLE_KEY');
const LINK_GUELTIG_S = 24 * 60 * 60;
const BUCKET = 'sources';
const opts = { auth: { persistSession: false, autoRefreshToken: false } };

const antwort = (status: number, daten: Record<string, unknown>) => Response.json(daten, { status });

Deno.serve(async (req) => {
  if (req.method !== 'POST') return antwort(405, { fehler: 'Nur POST' });

  // Nutzer selbst prüfen: verify_jwt der Plattform lässt auch den Publishable Key durch
  const token = req.headers.get('Authorization')?.replace(/^Bearer /, '') ?? '';
  const nutzer = createClient(URL_SUPABASE, PUBLISHABLE, {
    ...opts,
    global: { headers: { Authorization: `Bearer ${token}` } },
  });
  const { data: auth, error: authFehler } = await nutzer.auth.getUser(token);
  if (authFehler || !auth.user) return antwort(401, { fehler: 'Nicht angemeldet' });

  // Grenze vor dem Einlesen (Upload: Multipart-Overhead eingerechnet, die echte Größe wird danach geprüft). Ohne
  // Länge (chunked) ließe sich die Grenze umgehen – solche Anfragen werden abgewiesen. (Hinter Kong kommt das nicht
  // vor: Kong puffert den Body und setzt die Länge; die Prüfung gilt für einen Betrieb ohne puffernden Gateway.)
  const laenge = req.headers.get('content-length');
  if (laenge === null) return antwort(411, { fehler: 'Content-Length fehlt' });
  const json = (req.headers.get('content-type') ?? '').startsWith('application/json');
  if (Number(laenge) > (json ? 4096 : MAX_BYTES + 1024 * 1024)) {
    return antwort(413, { fehler: json ? 'Anfrage zu groß' : 'Datei zu groß (max. 20 MB)' });
  }

  try {
    if (json) return await erneut(req, nutzer);
    return await registrieren(req, nutzer, auth.user.id);
  } catch (e) {
    console.error('register-source', e instanceof Error ? e.message : e);
    return antwort(500, { fehler: 'Interner Fehler' });
  }
});

async function registrieren(req: Request, nutzer: SupabaseClient, nutzerId: string) {
  const notebookId = new URL(req.url).searchParams.get('notebook_id') ?? '';
  if (!UUID.test(notebookId)) return antwort(400, { fehler: 'notebook_id fehlt oder ist ungültig' });
  const form = await req.formData().catch(() => null);
  if (!form) return antwort(400, { fehler: 'Ungültiges Formular' });
  const datei = form.get('datei');
  if (!(datei instanceof File)) return antwort(400, { fehler: 'Keine Datei' });
  const bytes = new Uint8Array(await datei.arrayBuffer());
  if (bytes.length === 0) return antwort(400, { fehler: 'Datei ist leer' });
  if (bytes.length > MAX_BYTES) return antwort(413, { fehler: 'Datei zu groß (max. 20 MB)' });
  const typ = erkenneTyp(bytes, datei.name);
  if (!typ) return antwort(415, { fehler: 'Nur PDF, Text oder Markdown' });

  const pfad = speicherPfad(nutzerId, crypto.randomUUID(), datei.name);
  // Hochgeladen werden genau die geprüften Bytes – kein Zeitfenster zwischen Prüfung und Speicherung
  const upload = await nutzer.storage.from(BUCKET).upload(pfad, bytes, { contentType: typ, upsert: false });
  if (upload.error) return antwort(400, { fehler: 'Upload abgelehnt' });

  let quelleId: string | null = null;
  try {
    const { data, error } = await nutzer.from('sources').insert({
      notebook_id: notebookId,
      title: titel(form.get('titel')?.toString() ?? null, datei.name),
      storage_path: pfad,
      mime_type: typ,
      size_bytes: bytes.length,
    }).select('id').single();
    // RLS (42501): fremdes oder unbekanntes Notebook
    if (error?.code === '42501') {
      return await aufraeumen(nutzer, null, pfad, antwort(403, { fehler: 'Notebook nicht gefunden' }));
    }
    if (error) throw new Error(`Quelle anlegen: ${error.message}`);
    quelleId = data.id as string;

    const link = await nutzer.storage.from(BUCKET).createSignedUrl(pfad, LINK_GUELTIG_S);
    if (link.error) throw new Error(`signierte URL: ${link.error.message}`);
    const dienst = createClient(URL_SUPABASE, SECRET, opts);
    const { error: einreihen } = await dienst.rpc('enqueue_source', {
      p_source_id: quelleId,
      p_sha256: await sha256(bytes),
      p_download_url: link.data.signedUrl,
    });
    if (einreihen) throw new Error(`enqueue_source: ${einreihen.message}`);
    return antwort(201, { id: quelleId });
  } catch (e) {
    // Teilfehler: nichts Halbfertiges zurücklassen (Zeile ohne Prüfsumme, Datei ohne Quelle)
    return await aufraeumen(nutzer, quelleId, pfad, null, e);
  }
}

async function erneut(req: Request, nutzer: SupabaseClient) {
  const { source_id: id } = await req.json().catch(() => ({}));
  if (typeof id !== 'string' || !UUID.test(id)) return antwort(400, { fehler: 'source_id fehlt oder ist ungültig' });
  const { data: quelle } = await nutzer.from('sources')
    .select('id, storage_path, status, content_sha256').eq('id', id).maybeSingle();
  if (!quelle) return antwort(404, { fehler: 'Quelle nicht gefunden' });
  if (quelle.status !== 'failed') return antwort(409, { fehler: 'Nur fehlgeschlagene Quellen lassen sich wiederholen' });

  // Die Datei muss noch genau die geprüfte sein – sonst wäre Typ/Größe der Zeile nicht mehr belegt
  const { data: blob, error } = await nutzer.storage.from(BUCKET).download(quelle.storage_path);
  if (error || !blob) return antwort(409, { fehler: 'Datei nicht mehr vorhanden – bitte neu hochladen' });
  if (await sha256(new Uint8Array(await blob.arrayBuffer())) !== quelle.content_sha256) {
    return antwort(409, { fehler: 'Datei wurde geändert – bitte neu hochladen' });
  }
  const link = await nutzer.storage.from(BUCKET).createSignedUrl(quelle.storage_path, LINK_GUELTIG_S);
  if (link.error) throw new Error(`signierte URL: ${link.error.message}`);
  const dienst = createClient(URL_SUPABASE, SECRET, opts);
  const { error: einreihen } = await dienst.rpc('requeue_source', {
    p_source_id: id,
    p_download_url: link.data.signedUrl,
  });
  // Gleichzeitiger zweiter Retry: Die Quelle ist dann schon pending
  if (einreihen) return antwort(409, { fehler: 'Quelle wird bereits verarbeitet' });
  return antwort(200, { id });
}

async function aufraeumen(
  nutzer: SupabaseClient,
  quelleId: string | null,
  pfad: string,
  ergebnis: Response | null,
  fehler?: unknown,
) {
  // Scheitert das Aufräumen, bleibt etwas verwaist – zumindest im Log sichtbar machen
  if (quelleId) {
    const { error } = await nutzer.from('sources').delete().eq('id', quelleId);
    if (error) console.error('aufraeumen_quelle', quelleId, error.message);
  }
  const { error } = await nutzer.storage.from(BUCKET).remove([pfad]);
  if (error) console.error('aufraeumen_datei', pfad, error.message);
  if (ergebnis) return ergebnis;
  throw fehler;
}
