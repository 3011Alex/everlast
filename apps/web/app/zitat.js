import { UUID } from '../lib/supabase.js';

// Ein Zitat: „[n] Titel, S. x“, aufklappbar mit dem zitierten Auszug und – bei PDFs – dem Link zur Seite im Original.
// Zitate liegen in messages.citations; die Spalte ist nutzerschreibbar, deshalb jedes Feld prüfen (zitatGueltig)
// und nur Text rendern. Ältere Zitate ohne Auszug erscheinen wie bisher als Zeile.
export const zitatGueltig = (z) => Number.isInteger(z?.n) && typeof z.titel === 'string';

export default function Zitat({ z }) {
  const seite = Number.isInteger(z.page) && z.page > 0 ? z.page : null;
  const kopf = <><b>[{z.n}]</b> {z.titel}{seite ? `, S. ${seite}` : ''}</>;
  if (typeof z.auszug !== 'string' || !z.auszug) return kopf;
  return (
    <details>
      <summary>{kopf}</summary>
      <blockquote>{z.auszug}</blockquote>
      {seite && UUID.test(z.source_id ?? '') && (
        <a href={`/quellen/${z.source_id}/datei#page=${seite}`} target="_blank" rel="noopener">Im PDF öffnen (S. {seite})</a>
      )}
    </details>
  );
}
