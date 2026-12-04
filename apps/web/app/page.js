import { redirect } from 'next/navigation';
import { supabase } from '../lib/supabase.js';

export const dynamic = 'force-dynamic';

export default async function Start() {
  const sb = await supabase();
  const { data: { user } } = await sb.auth.getUser();
  if (!user) redirect('/login');

  const { data: notebooks, error } = await sb
    .from('notebooks')
    .select('id, title')
    .order('created_at', { ascending: false });

  return (
    <main>
      <h1>Deine Notebooks</h1>
      <p>Angemeldet als {user.email}</p>
      <form method="post" action="/notebooks">
        <input name="title" aria-label="Titel" placeholder="Titel des Notebooks" required maxLength={200} />
        <button>Anlegen</button>
      </form>
      {error ? <p role="alert">Notebooks konnten nicht geladen werden.</p> : (
        <ul>{notebooks.map((n) => <li key={n.id}><a href={`/notebooks/${n.id}`}>{n.title}</a></li>)}</ul>
      )}
      <form method="post" action="/auth/logout"><button>Abmelden</button></form>
    </main>
  );
}
