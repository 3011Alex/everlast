import { fehlerMelden } from '@everlast/sentry';
import { fremdeHerkunft, supabase, UUID, weiterleiten } from '../../../../lib/supabase.js';

// Höchstens 1000 (Grenze von Storage remove und lokal max_rows von PostgREST). Liefert PostgREST weniger (anders
// eingestelltes max_rows), stimmt die Schleife trotzdem: Sie endet erst bei einer leeren Seite.
const SEITE = 1000;

// Notebook löschen: erst alle Dateien seiner Quellen, dann das Notebook (Quellen, Chunks und Nachrichten hängen per
// Cascade daran). Die Kaskade der Datenbank erreicht den Storage nicht – andersherum blieben Dateien zurück, die
// niemand mehr findet (DSGVO). Bricht es mittendrin ab, lässt es sich einfach wiederholen.
export async function POST(request, { params }) {
  if (fremdeHerkunft(request)) return new Response('Fremde Herkunft', { status: 403 });
  const { id } = await params;
  if (!UUID.test(id)) return new Response('Unbekanntes Notebook', { status: 404 });
  const sb = await supabase();
  const { data: { user } } = await sb.auth.getUser();
  if (!user) return weiterleiten('/login');
  const fehler = (schritt, meldung) => {
    console.log(JSON.stringify({ zeit: new Date().toISOString(), ereignis: 'notebook_loeschen_fehler', schritt, fehler: meldung }));
    fehlerMelden(new Error(`Notebook löschen (${schritt}): ${meldung}`), { notebook_id: id });
    return weiterleiten(`/notebooks/${id}?fehler=fehler`);
  };

  // RLS: fremde Notebooks und Quellen sind schlicht nicht sichtbar
  const { data: notebook } = await sb.from('notebooks').select('id').eq('id', id).maybeSingle();
  if (!notebook) return new Response('Unbekanntes Notebook', { status: 404 });

  // Seitenweise: Dateien einer Seite löschen, dann die nächste. Storage meldet fehlende Dateien nicht als Fehler –
  // Löschen ist wiederholbar.
  for (let ab = 0; ; ) {
    const { data: quellen, error } = await sb.from('sources').select('storage_path').eq('notebook_id', id)
      .order('id').range(ab, ab + SEITE - 1);
    if (error) return fehler('quellen', error.message);
    if (quellen.length === 0) break;
    const { error: dateiFehler } = await sb.storage.from('sources').remove(quellen.map((q) => q.storage_path));
    if (dateiFehler) return fehler('dateien', dateiFehler.message);
    ab += quellen.length;
  }
  const { error } = await sb.from('notebooks').delete().eq('id', id);
  return error ? fehler('notebook', error.message) : weiterleiten('/');
}
