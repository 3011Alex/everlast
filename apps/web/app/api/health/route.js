// Health-Check für Docker, Caddy und das Release-Gate. „Gesund" heißt: Supabase ist erreichbar UND der
// konfigurierte Schlüssel wird akzeptiert – eine falsch konfigurierte Farbe fällt so vor dem Umschalten auf.
// Geprüft wird über Storage: Auth und PostgREST beantworten einige Anfragen auch mit ungültigem Schlüssel
// (lokales Supabase-Gateway), Storage weist ihn ab. Für anon liefert die Liste der Buckets dank RLS nur [].
export const dynamic = 'force-dynamic';

export async function GET() {
  const info = { color: process.env.APP_COLOR ?? 'dev', version: process.env.APP_VERSION ?? 'dev' };
  try {
    const antwort = await fetch(`${process.env.SUPABASE_URL}/storage/v1/bucket`, {
      headers: { apikey: process.env.SUPABASE_PUBLISHABLE_KEY ?? '' },
      signal: AbortSignal.timeout(2000),
      cache: 'no-store',
    });
    if (!antwort.ok) throw new Error(`Supabase antwortet mit ${antwort.status}`);
    return Response.json({ status: 'ok', ...info });
  } catch (fehler) {
    // Grund nur ins Log (docker logs), nicht in die öffentliche Antwort
    console.error('Health-Check fehlgeschlagen:', fehler.message ?? fehler);
    return Response.json({ status: 'fehler', ...info }, { status: 503 });
  }
}
