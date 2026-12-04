import { fremdeHerkunft, supabase, UUID, weiterleiten } from '../../../../../lib/supabase.js';

// Präsentation löschen (RLS: nur die eigene). Läuft sie gerade, bricht der Worker ab, sobald er es bemerkt.
export async function POST(request, { params }) {
  if (fremdeHerkunft(request)) return new Response('Fremde Herkunft', { status: 403 });
  const { id } = await params;
  if (!UUID.test(id)) return new Response('Unbekanntes Notebook', { status: 404 });
  const sb = await supabase();
  const { data: { user } } = await sb.auth.getUser();
  if (!user) return weiterleiten('/login');
  const { error } = await sb.from('presentations').delete().eq('notebook_id', id);
  return weiterleiten(error ? `/notebooks/${id}/praesentation?fehler=fehler` : `/notebooks/${id}`);
}
