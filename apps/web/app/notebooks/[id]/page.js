import { notFound, redirect } from 'next/navigation';
import { supabase, UUID } from '../../../lib/supabase.js';
import Kopf from '../../kopf.js';
import Zitat, { zitatGueltig } from '../../zitat.js';
import Ansicht from './ansicht.js';
import Chat from './chat.js';

export const dynamic = 'force-dynamic';

const STATUS = { pending: 'wartet', processing: 'wird verarbeitet', ready: 'bereit', failed: 'fehlgeschlagen' };
const FEHLER = {
  groesse: 'Datei zu groß (max. 20 MB).',
  typ: 'Nur PDF, Text- oder Markdown-Dateien.',
  wiederholen: 'Wiederholen nicht möglich – Datei bitte neu hochladen.',
  fehler: 'Das hat nicht geklappt. Bitte erneut versuchen.',
};

const PRAES = {
  pending: 'Wird erstellt – Antworten im Chat warten so lange.',
  processing: 'Wird erstellt – Antworten im Chat warten so lange.',
  ready: 'Fertig.',
  failed: 'Fehlgeschlagen.',
};

// pending ohne Prüfsumme wurde nie eingereiht: Upload abgebrochen, wartet nicht wirklich
const statusText = (q) => (q.status === 'pending' && !q.content_sha256 ? 'Upload abgebrochen' : STATUS[q.status]);

export default async function Notebook({ params, searchParams }) {
  const { id } = await params;
  const { fehler, loeschen, ansicht } = await searchParams;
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
  const { data: praes } = await sb.from('presentations').select('status').eq('notebook_id', id).maybeSingle();

  // Handy-Ansicht: Lösch-Dialog und Fehler (Hochladen, Löschen, Erneut) gehören zu den Quellen; sonst die gewählte,
  // sonst wo gerade etwas zu tun ist
  const start = loeschen || fehler ? 'quellen'
    : ['quellen', 'chat'].includes(ansicht) ? ansicht
      : laeuft || quellen.length === 0 ? 'quellen' : 'chat';

  const chatBereit = !laeuft && quellen.some((q) => q.status === 'ready');
  // Gespeicherter Verlauf; mit Chat steht die laufende Frage im selben Scrollbereich darunter
  const verlauf = (
    <>
      {nachrichten.length === 0 && <p className="leer">Noch keine Fragen. Die Antworten stützen sich nur auf die Quellen dieses Notebooks.</p>}
      {/* Antworten als reiner Text: React escapt, kein Markdown – eine Quelle kann nichts einbetten */}
      {nachrichten.map((n) => (n.role === 'user'
        ? <p key={n.id} className="blase frage" data-rolle={n.role}>{n.content}</p>
        : (
          <div key={n.id} className="blase antwort" data-rolle={n.role}>
            <p>{n.content}</p>
            {Array.isArray(n.citations) && n.citations.some(zitatGueltig) && (
              <ol className="zitate" data-zitate>
                {n.citations.filter(zitatGueltig).map((z) => (
                  <li key={z.n}><Zitat z={z} /></li>
                ))}
              </ol>
            )}
          </div>
        )))}
    </>
  );

  return (
    <>
      <Kopf email={user.email} titel={notebook.title} />
      <main className="inhalt notebook-seite">
        {/* Fortschritt der Verarbeitung: solange etwas läuft, alle 3 s neu laden */}
        {laeuft && !loeschen && <meta httpEquiv="refresh" content="3" />}
        <h1>{notebook.title}</h1>
        {fehler && <p className="meldung" role="alert">{FEHLER[fehler] ?? FEHLER.fehler}</p>}
        {error && <p className="meldung" role="alert">Quellen konnten nicht geladen werden.</p>}
        <Ansicht start={start} anzahlQuellen={quellen.length}>
          <section className="panel panel-quellen" aria-labelledby="quellen-titel">
            <h2 id="quellen-titel" className="panel-titel">Quellen · {quellen.length}</h2>
            <form className="hochladen" method="post" action={`/notebooks/${id}/quellen`} encType="multipart/form-data">
              <label htmlFor="datei">PDF, Text oder Markdown, bis 20 MB</label>
              <input id="datei" type="file" name="datei" required
                accept=".pdf,.txt,.md,application/pdf,text/plain,text/markdown" />
              <button className="knopf">Hochladen</button>
            </form>
            {quellen.length === 0 && <p className="leer">Noch keine Quellen. Lade eine Datei hoch, dann kannst du Fragen stellen.</p>}
            <ul className="quellen">
              {/* data-status genau einmal je Quelle: smoke.sh und last-ingest.sh zählen es */}
              {quellen.map((q) => (
                <li key={q.id} data-status={q.status}>
                  <div className="quelle-kopf">
                    <strong>{q.title}</strong>
                    <span className="pill">{statusText(q)}</span>
                  </div>
                  {q.error && <p className="quelle-fehler">{q.error}</p>}
                  <div className="quelle-aktionen">
                    {q.status === 'failed' && (
                      <form method="post" action={`/quellen/${q.id}/erneut`}>
                        <button className="knopf-text akzent" aria-label={`${q.title} erneut versuchen`}>Erneut versuchen</button>
                      </form>
                    )}
                    <form method="post" action={`/quellen/${q.id}/loeschen`}>
                      <button className="knopf-text" aria-label={`${q.title} löschen`}>Löschen</button>
                    </form>
                  </div>
                </li>
              ))}
            </ul>
            {laeuft && <p className="leer">Die Verarbeitung läuft im Hintergrund und kann einige Minuten dauern.</p>}
            {quellen.some((q) => q.status === 'ready') && (
              <div className="praes-karte">
                <strong>Präsentation</strong>
                <p>{PRAES[praes?.status] ?? 'Foliensatz aus den Quellen, jeder Punkt mit Beleg.'}</p>
                <a href={`/notebooks/${id}/praesentation`}>{praes?.status === 'ready' ? 'Präsentation ansehen' : 'Zur Präsentation'} ›</a>
              </div>
            )}
            {/* Bestätigung ohne JavaScript: Der Knopf erscheint erst nach dem Aufklappen. Während der Verarbeitung klappte
                der Meta-Refresh das Feld alle 3 s wieder zu – dort führt ein Link auf dieselbe Seite ohne Refresh */}
            {laeuft && !loeschen
              ? <p className="gefahrenzone"><a href={`/notebooks/${id}?loeschen=1`}>Notebook löschen …</a></p>
              : (
                <details className="gefahrenzone" open={Boolean(loeschen)}>
                  <summary>Notebook löschen</summary>
                  <p>Löscht das Notebook mit allen Quellen, Dateien und dem Chat-Verlauf. Das lässt sich nicht rückgängig machen.</p>
                  <form method="post" action={`/notebooks/${id}/loeschen`}><button className="knopf knopf-gefahr">Endgültig löschen</button></form>
                </details>
              )}
          </section>
          <section className="panel panel-chat" aria-labelledby="chat-titel">
            <h2 id="chat-titel" className="nur-vorlesen">Chat</h2>
            {/* Der Meta-Refresh oben würde einen laufenden Chat abbrechen – deshalb erst nach der Verarbeitung */}
            {chatBereit ? <Chat notebookId={id}>{verlauf}</Chat> : (
              <>
                <div className="verlauf"><div className="verlauf-inhalt">{verlauf}</div></div>
                <p className="chat-hinweis">
                  {laeuft ? 'Quellen werden verarbeitet – der Chat ist gleich verfügbar.'
                    : 'Sobald eine Quelle bereit ist, kannst du hier Fragen stellen.'}
                </p>
              </>
            )}
          </section>
        </Ansicht>
      </main>
    </>
  );
}
