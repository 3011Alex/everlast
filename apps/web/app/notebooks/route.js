import { fremdeHerkunft, supabase, weiterleiten } from '../../lib/supabase.js';

export async function POST(request) {
  if (fremdeHerkunft(request)) return new Response('Fremde Herkunft', { status: 403 });
  const form = await request.formData();
  const sb = await supabase();
  const { data: { user } } = await sb.auth.getUser();
  if (!user) return weiterleiten('/login');
  // owner_id setzt die Datenbank (auth.uid()); RLS prüft zusätzlich
  const { error } = await sb.from('notebooks').insert({ title: String(form.get('title') ?? '').trim() });
  return weiterleiten(error ? '/?fehler=1' : '/');
}
