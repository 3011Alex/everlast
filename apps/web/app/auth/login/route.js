import { fremdeHerkunft, supabase, weiterleiten } from '../../../lib/supabase.js';

export async function POST(request) {
  if (fremdeHerkunft(request)) return new Response('Fremde Herkunft', { status: 403 });
  const form = await request.formData();
  const sb = await supabase();
  const { error } = await sb.auth.signInWithPassword({
    email: String(form.get('email') ?? ''),
    password: String(form.get('password') ?? ''),
  });
  return weiterleiten(error ? '/login?fehler=1' : '/');
}
