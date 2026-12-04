import { fremdeHerkunft, registerSource, supabase, UUID, weiterleiten } from '../../../../lib/supabase.js';

// Quelle hochladen: Die App reicht das Formular nur an die Edge Function register-source weiter. Dort wird die
// Datei geprüft (Typ aus dem Inhalt, Größe), gespeichert und eingereiht – mit dem Token des Nutzers (RLS).
// Der Proxy (Session-Refresh) ist für diese Route ausgenommen: er puffert Request-Bodys nur bis 10 MB.
const MAX_ANFRAGE = 21 * 1024 * 1024; // wie Caddy: 20 MB Datei + Formular-Overhead
const CODES = { 413: 'groesse', 415: 'typ' };

export async function POST(request, { params }) {
  if (fremdeHerkunft(request)) return new Response('Fremde Herkunft', { status: 403 });
  const { id } = await params;
  if (!UUID.test(id)) return new Response('Unbekanntes Notebook', { status: 404 });
  const zurueck = (code) => weiterleiten(`/notebooks/${id}${code ? `?fehler=${code}` : ''}`);

  const laenge = Number(request.headers.get('content-length'));
  if (!(laenge > 0 && laenge <= MAX_ANFRAGE)) return zurueck('groesse');
  const sb = await supabase();
  const { data: { user } } = await sb.auth.getUser();
  if (!user) return weiterleiten('/login');

  // Puffern (max. 21 MB, siehe oben): so kommt die Function mit fester Content-Length an
  const res = await registerSource(sb, {
    query: `?notebook_id=${id}`,
    headers: { 'Content-Type': request.headers.get('content-type') ?? '' },
    body: await request.arrayBuffer(),
  });
  return zurueck(res?.ok ? null : (CODES[res?.status] ?? 'fehler'));
}
