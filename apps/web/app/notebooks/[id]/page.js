import { notFound, redirect } from 'next/navigation';
import { supabase, UUID } from '../../../lib/supabase.js';
import Chat from './chat.js';

export const dynamic = 'force-dynamic';

const STATUS = { pending: 'wartet', processing: 'wird verarbeitet', ready: 'bereit', failed: 'fehlgeschlagen' };
const FEHLER = {
  groesse: 'Datei zu groß (max. 20 MB).',
  typ: 'Nur PDF, Text- oder Markdown-Dateien.',
  wiederholen: 'Wiederholen nicht möglich – Datei bitte neu hochladen.',
  fehler: 'Das hat nicht geklappt. Bitte erneut versuchen.',
};

// Vorläufige Oberfläche (Etappe 4b); Gestaltung folgt in Etappe 4d
export default async function Notebook({ params, searchParams }) {
  const { id } = await params;
  const { fehler, loeschen } = await searchParams;
  if (!UUID.test(id)) notFound();
  const sb = await supabase();
  const { data: { user } } = await sb.auth.getUser();
  if (!user) redirect('/login');

  // RLS: fremde Notebooks sind schlicht nicht sichtbar
  const { data: notebook } = await sb.from('notebooks').select('id, title').eq('id', id).maybeSingle();
  if (!notebook) notFound();
  const { data, error } = await sb
    .from('sources')
    .select('id, title, status, error, content_sha256')
    .eq('notebook_id', id)
    .order('created_at');
  const quellen = data ?? [];
  // Nur echte Vorgänge: pending ohne Prüfsumme wurde nie eingereiht (abgebrochener Upload) – dafür nicht endlos neu laden
  const laeuft = quellen.some((q) => q.status === 'processing' || (q.status === 'pending' && q.content_sha256));
  // Die neuesten 100 Nachrichten, in zeitlicher Reihenfolge angezeigt
  const { data: neueste } = await sb
    .from('messages')
    .select('id, role, content, citations')
    .eq('notebook_id', id)
    .order('created_at', { ascending: false })
    .limit(100);
  const nachrichten = (neueste ?? []).reverse();

  return (
    <main>
      {/* Fortschritt der Verarbeitung: solange etwas läuft, alle 3 s neu laden */}
      {laeuft && !loeschen && <meta httpEquiv="refresh" content="3" />}
      <p><a href="/">← Alle Notebooks</a></p>
      <h1>{notebook.title}</h1>
      {fehler && <p role="alert">{FEHLER[fehler] ?? FEHLER.fehler}</p>}
      {error && <p role="alert">Quellen konnten nicht geladen werden.</p>}
      <h2>Quellen</h2>
      <form method="post" action={`/notebooks/${id}/quellen`} encType="multipart/form-data">
        <input type="file" name="datei" aria-label="Datei" required
          accept=".pdf,.txt,.md,application/pdf,text/plain,text/markdown" />
        <button>Hochladen</button>
      </form>
      <ul>
        {quellen.map((q) => (
          <li key={q.id} data-status={q.status}>
            {q.title} – {STATUS[q.status]}{q.error ? ` (${q.error})` : ''}
            {q.status === 'failed' && (
              <form method="post" action={`/quellen/${q.id}/erneut`}><button>Erneut versuchen</button></form>
            )}
            <form method="post" action={`/quellen/${q.id}/loeschen`}><button>Löschen</button></form>
          </li>
        ))}
      </ul>
      <h2>Chat</h2>
      {/* Antworten als reiner Text: React escapt, kein Markdown – eine Quelle kann nichts einbetten */}
      {nachrichten.map((n) => (
        <div key={n.id} data-rolle={n.role}>
          <p style={{ whiteSpace: 'pre-wrap' }}><strong>{n.role === 'user' ? 'Du' : 'Antwort'}:</strong> {n.content}</p>
          {n.citations.length > 0 && (
            <ul data-zitate>
              {n.citations.map((z) => (
                <li key={z.n}>[{z.n}] {z.titel}{z.page ? `, S. ${z.page}` : ''}</li>
              ))}
            </ul>
          )}
        </div>
      ))}
      {/* Der Meta-Refresh oben würde einen laufenden Chat abbrechen – deshalb erst nach der Verarbeitung */}
      {laeuft ? <p>Quellen werden verarbeitet – der Chat ist gleich verfügbar.</p> : <Chat notebookId={id} />}
      {/* Bestätigung ohne JavaScript: Der Knopf erscheint erst nach dem Aufklappen. Während der Verarbeitung klappte
          der Meta-Refresh das Feld alle 3 s wieder zu – dort führt ein Link auf dieselbe Seite ohne Refresh */}
      {laeuft && !loeschen ? <p><a href={`/notebooks/${id}?loeschen=1`}>Notebook löschen …</a></p> : <details open={Boolean(loeschen)}>
        <summary>Notebook löschen</summary>
        <p>Löscht das Notebook mit allen Quellen, Dateien und dem Chat-Verlauf. Das lässt sich nicht rückgängig machen.</p>
        <form method="post" action={`/notebooks/${id}/loeschen`}><button>Endgültig löschen</button></form>
      </details>}
    </main>
  );
}
