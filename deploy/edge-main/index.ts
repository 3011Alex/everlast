// Router der Edge Runtime im Live-Aufbau (die Supabase-CLI bringt lokal einen eigenen mit): startet für
// /register-source einen Worker mit der Edge Function. Nur diese eine Function ist erreichbar – kein Pfad aus der
// Anfrage landet ungeprüft im Dateisystem. Die Anmeldung prüft die Function selbst.
//
// Die Function kommt als fertiges Bündel (eszip, vom Dienst „functions-bundle“ samt supabase-js gebaut): Die Edge
// Runtime braucht so zur Laufzeit kein Internet und hängt nur im internen Netz – sie hält den Service-Role-Key.
const FUNCTIONS = new Set(['register-source']);
// Einmal je Start lesen (der Health-Check der Web-App ruft die Function alle paar Sekunden auf)
const BUENDEL = new Map([...FUNCTIONS].map((name) => [name, Deno.readFile(`/bundle/${name}.eszip`)]));

Deno.serve(async (req: Request) => {
  const name = new URL(req.url).pathname.split('/')[1] ?? '';
  if (!FUNCTIONS.has(name)) return Response.json({ fehler: 'Unbekannte Function' }, { status: 404 });
  try {
    const servicePath = `/konfig/repo/supabase/functions/${name}`;
    // @ts-ignore EdgeRuntime gibt es nur in der Edge Runtime
    const worker = await EdgeRuntime.userWorkers.create({
      servicePath,
      maybeEszip: await BUENDEL.get(name),
      maybeEntrypoint: `file://${servicePath}/index.ts`,
      memoryLimitMb: 150,
      workerTimeoutMs: 2 * 60_000,
      noModuleCache: false,
      importMapPath: null,
      // Nur was die Function braucht (Supabase-URL und Schlüssel), nicht die ganze Umgebung
      envVars: ['SUPABASE_URL', 'SUPABASE_ANON_KEY', 'SUPABASE_SERVICE_ROLE_KEY'].map((k) => [k, Deno.env.get(k) ?? '']),
    });
    return await worker.fetch(req);
  } catch (e) {
    console.error('edge-main', e instanceof Error ? e.message : e);
    return Response.json({ fehler: 'Interner Fehler' }, { status: 500 });
  }
});
