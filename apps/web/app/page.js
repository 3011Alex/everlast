import { redirect } from 'next/navigation';
import { supabase } from '../lib/supabase.js';
import Kopf from './kopf.js';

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
    <>
      <Kopf email={user.email} />
      <main className="inhalt">
        <h1>Deine Notebooks</h1>
        <form className="anlegen" method="post" action="/notebooks">
          <label htmlFor="titel" className="nur-vorlesen">Titel des neuen Notebooks</label>
          <input id="titel" name="title" placeholder="Titel des neuen Notebooks" required maxLength={200} />
          <button className="knopf">Anlegen</button>
        </form>
        {error ? <p className="meldung" role="alert">Notebooks konnten nicht geladen werden.</p>
          : notebooks.length === 0 ? <p className="leer">Noch keine Notebooks. Lege oben das erste an.</p>
            : (
              <ul className="notebooks">
                {/* href bleibt das letzte Attribut vor dem Titel: smoke.sh und last-ingest.sh finden das Notebook so */}
                {notebooks.map((n) => <li key={n.id}><a href={`/notebooks/${n.id}`}>{n.title}</a></li>)}
              </ul>
            )}
      </main>
    </>
  );
}
