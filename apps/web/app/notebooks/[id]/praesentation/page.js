import { notFound, redirect } from 'next/navigation';
import { supabase, UUID } from '../../../../lib/supabase.js';
import Kopf from '../../../kopf.js';
import Zitat, { zitatGueltig } from '../../../zitat.js';
import Drucken from './drucken.js';

export const dynamic = 'force-dynamic';

const FEHLER = {
  laeuft: 'Es wird gerade schon eine Präsentation erstellt (hier oder in einem anderen Notebook). Bitte warten, bis sie fertig ist.',
  quellen: 'Dafür braucht es mindestens eine verarbeitete Quelle.',
  fehler: 'Das hat nicht geklappt. Bitte erneut versuchen.',
};

// Präsentation aus den Quellen eines Notebooks (ADR 0011). Ohne JavaScript bedienbar: Folienwahl per Link (?folie=n),
// alle Folien stehen im HTML – auf dem Bildschirm nur die gewählte, im Druck (PDF) alle, eine je Seite.
export default async function Praesentation({ params, searchParams }) {
  const { id } = await params;
  const { folie, fehler } = await searchParams;
  if (!UUID.test(id)) notFound();
  const sb = await supabase();
  const { data: { user } } = await sb.auth.getUser();
  if (!user) redirect('/login');

  const { data: notebook } = await sb.from('notebooks').select('id, title').eq('id', id).maybeSingle();
  if (!notebook) notFound();
  const { data: p, error } = await sb.from('presentations')
    .select('status, error, titel, folien, quellen').eq('notebook_id', id).maybeSingle();
  const laeuft = p?.status === 'pending' || p?.status === 'processing';
  const basis = `/notebooks/${id}/praesentation`;

  const folien = p?.status === 'ready' && Array.isArray(p.folien) ? p.folien : [];
  const quellen = new Map((Array.isArray(p?.quellen) ? p.quellen : []).filter(zitatGueltig).map((z) => [z.n, z]));
  const aktuell = Math.min(Math.max(Number.parseInt(folie, 10) || 1, 1), Math.max(folien.length, 1));
  // Quellen einer Folie: jede zitierte Nummer einmal, in Reihenfolge des ersten Auftretens
  const belege = (f) => [...new Set((f.punkte ?? []).flatMap((pt) => pt.quellen ?? []))].map((n) => quellen.get(n)).filter(Boolean);

  const erstellen = (text) => (
    <form method="post" action={`${basis}/erstellen`}><button className="knopf">{text}</button></form>
  );
  const loeschen = (text) => (
    <form method="post" action={`${basis}/loeschen`}><button className="knopf-leise">{text}</button></form>
  );

  return (
    <>
      <Kopf email={user.email} titel={notebook.title} titelHref={`/notebooks/${id}`} unterseite="Präsentation" />
      <main className="inhalt praes" data-praesentation={p?.status ?? 'keine'}>
        {/* Fortschritt: solange erstellt wird, alle 5 s neu laden (die Seite hat keine Eingaben, die verloren gingen) */}
        {laeuft && <meta httpEquiv="refresh" content={`5;url=${basis}`} />}
        {/* Handy: die Brotkrumen sind ausgeblendet – der Weg zurück steht oben */}
        <p className="praes-zurueck"><a href={`/notebooks/${id}`}>‹ {notebook.title}</a></p>
        <div className="praes-kopf">
          <h1>{folien.length ? p.titel : 'Präsentation'}</h1>
          {folien.length > 0 && (
            <div className="praes-aktionen">
              <Drucken />
              {erstellen('Neu erstellen')}
              {loeschen('Löschen')}
            </div>
          )}
        </div>
        {fehler && <p className="meldung" role="alert">{Object.hasOwn(FEHLER, fehler) ? FEHLER[fehler] : FEHLER.fehler}</p>}
        {error && <p className="meldung" role="alert">Die Präsentation konnte nicht geladen werden.</p>}

        {!error && !p && (
          <div className="praes-hinweis">
            <p>Erstellt aus den Quellen dieses Notebooks einen Foliensatz mit 3 bis 8 Folien. Jeder Punkt nennt seine Quelle,
              bei PDFs mit Seite. Das dauert je nach Modell einige Minuten.</p>
            {erstellen('Präsentation erstellen')}
          </div>
        )}
        {laeuft && (
          <div className="praes-hinweis" role="status">
            <p><strong>Wird erstellt …</strong> Die Seite aktualisiert sich selbst. Solange das Modell daran arbeitet,
              warten Antworten im Chat, bis es fertig ist.</p>
            {loeschen('Abbrechen')}
          </div>
        )}
        {p?.status === 'failed' && (
          <div className="praes-hinweis praes-fehler">
            <p><strong>Das hat nicht geklappt.</strong> {p.error}</p>
            {erstellen('Erneut versuchen')}
          </div>
        )}

        {folien.length > 0 && (
          <div className="folienleiste">
            <nav className="folien-nav" aria-label="Folien">
              <p className="panel-titel">{folien.length} Folien</p>
              <ol>
                {folien.map((f, i) => (
                  <li key={i}>
                    <a href={`${basis}?folie=${i + 1}`} aria-current={i + 1 === aktuell ? 'page' : undefined}>
                      <span>{i + 1}</span>{f.titel}
                    </a>
                  </li>
                ))}
              </ol>
            </nav>
            {/* Handy: Folienwahl als Aufklapper statt Leiste */}
            <details className="folien-wahl">
              <summary><span className="nur-vorlesen">Folie wählen: </span>{aktuell} · {folien[aktuell - 1].titel}</summary>
              <ol>
                {folien.map((f, i) => (
                  <li key={i}><a href={`${basis}?folie=${i + 1}`} aria-current={i + 1 === aktuell ? 'page' : undefined}>{i + 1} · {f.titel}</a></li>
                ))}
              </ol>
            </details>
            <div className="folien">
              {/* Modell-Ausgabe als reiner Text: React escapt, kein Markdown */}
              {folien.map((f, i) => (
                <section key={i} className={i + 1 === aktuell ? 'folie-block' : 'folie-block folie-aus'} data-folie={i + 1}
                  aria-label={`Folie ${i + 1} von ${folien.length}`}>
                  <div className="folie">
                    <h2>{f.titel}</h2>
                    <ul>
                      {(f.punkte ?? []).map((pt, j) => (
                        <li key={j}>{pt.text}{(pt.quellen ?? []).map((n) => <sup key={n}> [{n}]</sup>)}</li>
                      ))}
                    </ul>
                  </div>
                  {belege(f).length > 0 && (
                    <ol className="zitate folie-quellen" aria-label="Quellen dieser Folie">
                      {belege(f).map((z) => <li key={z.n}><Zitat z={z} /></li>)}
                    </ol>
                  )}
                </section>
              ))}
              <nav className="blaettern" aria-label="Blättern">
                {aktuell > 1 ? <a className="knopf-leise" href={`${basis}?folie=${aktuell - 1}`}>‹ Zurück</a> : <span />}
                {aktuell < folien.length && <a className="knopf" href={`${basis}?folie=${aktuell + 1}`}>Weiter ›</a>}
              </nav>
            </div>
          </div>
        )}
      </main>
    </>
  );
}
