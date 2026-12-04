// Fehlerberichte an Sentry für Web-App und Worker (serverseitig) – nur, wenn SENTRY_DSN gesetzt ist (ohne init
// sendet das SDK nichts). Das SDK wird trotzdem immer geladen: So zeigt schon jeder Start (Healthcheck), dass es im
// Image vollständig ist.
import * as Sentry from '@sentry/node';

// Ab SDK v11 sammelt Sentry standardmäßig fast alles (Header, Bodies, DB-Parameter, lokale Variablen im
// Stacktrace) – hier stünden Fragen, Antworten, Dateiinhalte und signierte Storage-URLs. Daten bei Sentry erreicht
// kein Löschen eines Notebooks; deshalb wird jede Sammlung ausdrücklich abgeschaltet.
const DATEN_SAMMLUNG = {
  userInfo: false,
  cookies: false,
  httpHeaders: false,
  httpBodies: [],
  urlQueryParams: false,
  graphQL: { document: false, variables: false },
  genAI: { inputs: false, outputs: false },
  mcp: { inputs: false, outputs: false },
  databaseQueryData: false,
  queues: false,
  stackFrameVariables: false,
};

// beenden: Unbehandelte Promise-Ablehnung beendet den Prozess wie ohne SDK (Worker: Docker startet neu). Der
// Next-Server behandelt sie selbst – dort bleibt es beim Standard des SDK.
export function sentryOptionen(env = process.env, { beenden = false } = {}) {
  return {
    dsn: env.SENTRY_DSN,
    release: env.APP_VERSION,
    environment: env.SENTRY_ENVIRONMENT ?? 'local',
    initialScope: { tags: { farbe: env.APP_COLOR ?? 'keine' } }, // Blue/Green: welche Farbe meldet den Fehler
    dataCollection: DATEN_SAMMLUNG,
    maxBreadcrumbs: 0, // HTTP-Breadcrumbs enthielten URLs (z. B. signierte Storage-Links)
    beforeSend: bereinigen,
    integrations: beenden ? [Sentry.onUnhandledRejectionIntegration({ mode: 'strict' })] : [],
  };
}

export function sentryStarten(einstellungen) {
  if (process.env.SENTRY_DSN) Sentry.init(sentryOptionen(process.env, einstellungen));
}

export function fehlerMelden(e, daten) {
  Sentry.captureException(e, { extra: daten });
}

// Vor dem Beenden noch offene Berichte senden (höchstens 2 s)
export const sentryLeeren = () => Sentry.close(2000);

// Zweite Sicherung vor dem Versand: Anfrage-Details, Nutzer, Breadcrumbs und Variablen in Stack-Frames entfernen
export function bereinigen(event) {
  if (event.request) {
    if (event.request.url) event.request.url = event.request.url.split('?')[0];
    delete event.request.env;
    delete event.request.cookies;
    delete event.request.headers;
    delete event.request.data;
    delete event.request.query_string;
  }
  delete event.user;
  delete event.breadcrumbs;
  for (const wert of event.exception?.values ?? []) {
    for (const frame of wert.stacktrace?.frames ?? []) delete frame.vars;
  }
  return event;
}
