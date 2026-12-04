import { fremdeHerkunft, supabase, UUID, weiterleiten } from '../../../../../lib/supabase.js';

// Präsentation anfordern: fertige oder gescheiterte löschen, neu anlegen. Alles mit dem Token des Nutzers – RLS
// prüft Besitz und ob eine Quelle verarbeitet ist; ein Trigger reiht ein (ADR 0011).
export async function POST(request, { params }) {
  if (fremdeHerkunft(request)) return new Response('Fremde Herkunft', { status: 403 });
  const { id } = await params;
  if (!UUID.test(id)) return new Response('Unbekanntes Notebook', { status: 404 });
  const sb = await supabase();
  const { data: { user } } = await sb.auth.getUser();
  if (!user) return weiterleiten('/login');
  const { data: notebook } = await sb.from('notebooks').select('id').eq('id', id).maybeSingle();
  if (!notebook) return new Response('Unbekanntes Notebook', { status: 404 });

  const ziel = `/notebooks/${id}/praesentation`;
  const { error: loeschFehler } = await sb.from('presentations').delete().eq('notebook_id', id).in('status', ['ready', 'failed']);
  if (loeschFehler) return weiterleiten(`${ziel}?fehler=fehler`);
  const { error } = await sb.from('presentations').insert({ notebook_id: id });
  // 23505: es läuft schon eine (in diesem oder einem anderen Notebook); 42501: keine verarbeitete Quelle
  if (error) return weiterleiten(`${ziel}?fehler=${{ 23505: 'laeuft', 42501: 'quellen' }[error.code] ?? 'fehler'}`);
  return weiterleiten(ziel);
}
