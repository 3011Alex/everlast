import { fremdeHerkunft, supabase, UUID, weiterleiten } from '../../../../lib/supabase.js';

// Quelle löschen: erst die Datei, dann die Zeile (Chunks hängen per Cascade daran). Andersherum bliebe bei einem
// Abbruch eine Datei ohne Quelle zurück, die niemand mehr findet (DSGVO).
export async function POST(request, { params }) {
  if (fremdeHerkunft(request)) return new Response('Fremde Herkunft', { status: 403 });
  const { id } = await params;
  if (!UUID.test(id)) return new Response('Unbekannte Quelle', { status: 404 });
  const sb = await supabase();
  const { data: { user } } = await sb.auth.getUser();
  if (!user) return weiterleiten('/login');
  const { data: quelle } = await sb.from('sources').select('notebook_id, storage_path').eq('id', id).maybeSingle();
  if (!quelle) return new Response('Unbekannte Quelle', { status: 404 });

  // Storage meldet bei fehlender Datei keinen Fehler (leere Liste) – Löschen ist damit wiederholbar
  const { error: dateiFehler } = await sb.storage.from('sources').remove([quelle.storage_path]);
  if (dateiFehler) return weiterleiten(`/notebooks/${quelle.notebook_id}?fehler=fehler`);
  const { error } = await sb.from('sources').delete().eq('id', id);
  // ansicht=quellen: auf dem Handy bleibt die Liste sichtbar, aus der gelöscht wurde
  return weiterleiten(`/notebooks/${quelle.notebook_id}?${error ? 'fehler=fehler' : 'ansicht=quellen'}`);
}
