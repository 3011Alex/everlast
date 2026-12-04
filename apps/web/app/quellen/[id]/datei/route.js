import { supabase, UUID, weiterleiten } from '../../../../lib/supabase.js';

// Originaldatei einer eigenen Quelle anzeigen (Zitat-Link „Im PDF öffnen“). Nur mit dem Token des Nutzers: RLS
// entscheidet über die Zeile, die Storage-Policy über die Datei. Durchgereicht als Stream, nicht gepuffert (bis 20 MB).
// Text und Markdown gehen als text/plain hinaus: Der Browser rendert hochgeladene Inhalte nie als HTML.
const TYP = {
  'application/pdf': 'application/pdf',
  'text/plain': 'text/plain; charset=utf-8',
  'text/markdown': 'text/plain; charset=utf-8',
};

export async function GET(request, { params }) {
  const { id } = await params;
  if (!UUID.test(id)) return new Response('Unbekannte Quelle', { status: 404 });
  const sb = await supabase();
  const { data: { user } } = await sb.auth.getUser();
  if (!user) return weiterleiten('/login');
  const { data: quelle } = await sb.from('sources').select('title, storage_path, mime_type').eq('id', id).maybeSingle();
  if (!quelle || !TYP[quelle.mime_type]) return new Response('Unbekannte Quelle', { status: 404 });

  const { data: { session } } = await sb.auth.getSession();
  const pfad = quelle.storage_path.split('/').map(encodeURIComponent).join('/');
  // Zeitlimit nur bis zu den Kopfzeilen: Das Durchreichen dauert so lange, wie der Browser liest (langsames Netz).
  // Bricht der Browser ab, endet auch der Abruf beim Storage (auch wenn Storage mitten im Body hängen bleibt).
  const abbruch = new AbortController();
  request.signal?.addEventListener('abort', () => abbruch.abort());
  const zeit = setTimeout(() => abbruch.abort(), 60_000);
  const res = await fetch(`${process.env.SUPABASE_URL}/storage/v1/object/authenticated/sources/${pfad}`, {
    headers: { Authorization: `Bearer ${session?.access_token}`, apikey: process.env.SUPABASE_PUBLISHABLE_KEY },
    signal: abbruch.signal,
  }).catch(() => null);
  clearTimeout(zeit);
  // Storage meldet eine fehlende Datei je nach Version mit 400 oder 404
  if (!res?.ok) return new Response('Datei nicht abrufbar', { status: res && res.status < 500 ? 404 : 502 });

  // Dateiname: UTF-8 nach RFC 5987 (dort sind auch ' ( ) * zu kodieren), dazu ein ASCII-Ersatz ohne Anführungs-
  // und Steuerzeichen
  const ascii = quelle.title.replace(/[^A-Za-z0-9._-]/g, '_');
  const utf8 = encodeURIComponent(quelle.title).replace(/['()*]/g, (c) => `%${c.charCodeAt(0).toString(16).toUpperCase()}`);
  const kopf = {
    'Content-Type': TYP[quelle.mime_type],
    'Content-Disposition': `inline; filename="${ascii}"; filename*=UTF-8''${utf8}`,
    'Cache-Control': 'private, no-store',
    'X-Content-Type-Options': 'nosniff',
  };
  // Länge nur ohne Kompression: fetch entpackt, die Länge der gepackten Daten stimmte dann nicht mehr
  const laenge = res.headers.get('content-length');
  if (laenge && !res.headers.get('content-encoding')) kopf['Content-Length'] = laenge;
  return new Response(res.body, { headers: kopf });
}
