// Health-Check für Docker, Caddy und das Release-Gate. „Gesund" heißt: Supabase ist erreichbar UND der
// konfigurierte Schlüssel wird akzeptiert – eine falsch konfigurierte Farbe fällt so vor dem Umschalten auf.
// Geprüft wird über Storage: Auth und PostgREST beantworten einige Anfragen auch mit ungültigem Schlüssel
// (lokales Supabase-Gateway), Storage weist ihn ab. Für anon liefert die Liste der Buckets dank RLS nur [].
// Zusätzlich die Edge Function für Uploads: Sie beantwortet GET mit 405; 5xx heißt, die Edge Runtime fehlt.
export const dynamic = 'force-dynamic';

const abfrage = (pfad) =>
  fetch(`${process.env.SUPABASE_URL}${pfad}`, {
    headers: { apikey: process.env.SUPABASE_PUBLISHABLE_KEY ?? '' },
    signal: AbortSignal.timeout(2000),
    cache: 'no-store',
  });

export async function GET() {
  const info = { color: process.env.APP_COLOR ?? 'dev', version: process.env.APP_VERSION ?? 'dev' };
  try {
    const [storage, edge] = await Promise.all([
      abfrage('/storage/v1/bucket'),
      abfrage('/functions/v1/register-source'),
    ]);
    // Bodies nicht gebraucht: verwerfen, damit die Verbindungen sofort frei werden
    storage.body?.cancel();
    edge.body?.cancel();
    if (!storage.ok) throw new Error(`Supabase antwortet mit ${storage.status}`);
    if (edge.status >= 500) throw new Error(`Edge Function antwortet mit ${edge.status}`);
    return Response.json({ status: 'ok', ...info });
  } catch (fehler) {
    // Grund nur ins Log (docker logs), nicht in die öffentliche Antwort
    console.error('Health-Check fehlgeschlagen:', fehler.message ?? fehler);
    return Response.json({ status: 'fehler', ...info }, { status: 503 });
  }
}
