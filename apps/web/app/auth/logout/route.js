import { fremdeHerkunft, supabase, weiterleiten } from '../../../lib/supabase.js';

export async function POST(request) {
  if (fremdeHerkunft(request)) return new Response('Fremde Herkunft', { status: 403 });
  const sb = await supabase();
  await sb.auth.signOut();
  return weiterleiten('/login');
}
