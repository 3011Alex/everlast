import { NextResponse } from 'next/server';
import { createServerClient } from '@supabase/ssr';
import { COOKIE_NAME } from './lib/supabase.js';

// Session-Refresh vor jeder Seite: Ist das Access-Token abgelaufen, erneuert Supabase es mit dem Refresh-Token und
// der Proxy schreibt die neuen Cookies in die Antwort. Server Components können selbst keine Cookies setzen –
// ohne Proxy würde das Token zwar serverseitig erneuert, im Browser bliebe aber das alte (rotierte) Refresh-Token.
export async function proxy(request) {
  let response = NextResponse.next({ request });
  const client = createServerClient(process.env.SUPABASE_URL, process.env.SUPABASE_PUBLISHABLE_KEY, {
    // Ist Supabase nicht erreichbar, nicht ~25 s Wiederholungen abwarten – die Seite dahinter versucht es ohnehin
    global: { fetch: (url, opt) => fetch(url, { ...opt, signal: AbortSignal.timeout(5000) }) },
    cookieOptions: { name: COOKIE_NAME, httpOnly: true },
    cookies: {
      getAll: () => request.cookies.getAll(),
      setAll: (liste, header) => {
        // Neue Werte auch in den Request: die Seite dahinter sieht so schon die erneuerte Session
        for (const { name, value } of liste) request.cookies.set(name, value);
        response = NextResponse.next({ request });
        for (const { name, value, options } of liste) response.cookies.set(name, value, options);
        // u. a. Cache-Control: private – Antworten mit Session-Cookies dürfen nicht in geteilte Caches
        for (const [k, v] of Object.entries(header ?? {})) response.headers.set(k, v);
      },
    },
  });
  // getClaims prüft das Token und erneuert es bei Bedarf; die eigentliche Berechtigung prüft jede Route selbst (RLS)
  await client.auth.getClaims();
  return response;
}

export const config = {
  // Nicht für statische Dateien und den Health-Check (kein Nutzerkontext, wird sekündlich abgefragt) und nicht
  // für den Upload: Next puffert Bodys für den Proxy nur bis 10 MB und kürzt größere stillschweigend
  matcher: ['/((?!_next/static|_next/image|favicon.ico|api/health$|notebooks/[^/]+/quellen$).*)'],
};
