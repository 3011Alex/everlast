import { createServerClient } from '@supabase/ssr';
import { cookies } from 'next/headers';

// Fester Cookie-Name: Standard wäre ein Name aus dem Hostnamen der Supabase-URL. Server (interne URL) und ein
// späterer Browser-Client (öffentliche URL) würden sonst verschiedene Cookies lesen.
export const COOKIE_NAME = 'sb-everlast-auth-token';

// Supabase-Client mit dem Token des angemeldeten Nutzers – RLS entscheidet, was er sieht.
// Konfiguration kommt zur Laufzeit aus der Umgebung (kein NEXT_PUBLIC_*): ein Image für alle Farben/Umgebungen.
export async function supabase() {
  const store = await cookies();
  return createServerClient(process.env.SUPABASE_URL, process.env.SUPABASE_PUBLISHABLE_KEY, {
    // httpOnly: Das Token ist für Skripte im Browser unsichtbar (Schutz bei XSS). Die App spricht nur
    // serverseitig mit Supabase; braucht ein Browser-Client später das Token, ist das neu abzuwägen.
    cookieOptions: { name: COOKIE_NAME, httpOnly: true },
    cookies: {
      getAll: () => store.getAll(),
      setAll: (liste) => {
        try {
          for (const { name, value, options } of liste) store.set(name, value, options);
        } catch {
          // In Server Components lassen sich keine Cookies setzen; Login/Logout laufen über Route-Handler.
        }
      },
    },
  });
}

// Schutz gegen Cross-Site-Formulare (CSRF): Browser senden bei POST den Origin-Header mit. Weicht er vom Host ab,
// kommt das Formular von einer fremden Seite. (SameSite=Lax schützt die Session-Cookies zusätzlich.)
export function fremdeHerkunft(request) {
  const origin = request.headers.get('origin');
  if (origin === null) return false;
  try {
    return new URL(origin).host !== request.headers.get('host');
  } catch {
    return true;
  }
}

export const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/;

// Aufruf der Edge Function register-source mit dem Token des angemeldeten Nutzers (sie prüft alles selbst)
export async function registerSource(sb, { query = '', ...init }) {
  const { data: { session } } = await sb.auth.getSession();
  if (!session) return null;
  return fetch(`${process.env.SUPABASE_URL}/functions/v1/register-source${query}`, {
    method: 'POST',
    ...init,
    headers: {
      ...init.headers,
      Authorization: `Bearer ${session.access_token}`,
      apikey: process.env.SUPABASE_PUBLISHABLE_KEY,
    },
    signal: AbortSignal.timeout(120_000),
  }).catch(() => null);
}

// Relative Weiterleitung nach einem Formular-POST: unabhängig davon, unter welchem Host die App hinter Caddy läuft.
export function weiterleiten(pfad) {
  return new Response(null, { status: 303, headers: { Location: pfad } });
}
