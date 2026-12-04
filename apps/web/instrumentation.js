// Sentry (nur serverseitig, nur mit SENTRY_DSN; Konfiguration in packages/sentry). Kein Browser-SDK: Die CSP
// erlaubt nur Verbindungen zur eigenen Herkunft, und Fehlerberichte aus dem Browser brächten vor allem Nutzerdaten.
export async function register() {
  if (process.env.NEXT_RUNTIME === 'nodejs') (await import('@everlast/sentry')).sentryStarten();
}

// Unbehandelte Fehler in Seiten und Route-Handlern
export async function onRequestError(fehler, request, kontext) {
  if (process.env.NEXT_RUNTIME !== 'nodejs') return;
  (await import('@everlast/sentry')).fehlerMelden(fehler, { methode: request.method, route: kontext.routePath });
}
