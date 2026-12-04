import { fremdeHerkunft, registerSource, supabase, UUID, weiterleiten } from '../../../../lib/supabase.js';

// Fehlgeschlagene Quelle erneut verarbeiten (Edge Function prüft, ob die Datei noch die geprüfte ist)
export async function POST(request, { params }) {
  if (fremdeHerkunft(request)) return new Response('Fremde Herkunft', { status: 403 });
  const { id } = await params;
  if (!UUID.test(id)) return new Response('Unbekannte Quelle', { status: 404 });
  const sb = await supabase();
  const { data: { user } } = await sb.auth.getUser();
  if (!user) return weiterleiten('/login');
  const { data: quelle } = await sb.from('sources').select('notebook_id').eq('id', id).maybeSingle();
  if (!quelle) return new Response('Unbekannte Quelle', { status: 404 });

  const res = await registerSource(sb, {
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify({ source_id: id }),
  });
  return weiterleiten(`/notebooks/${quelle.notebook_id}${res?.ok ? '' : '?fehler=wiederholen'}`);
}
