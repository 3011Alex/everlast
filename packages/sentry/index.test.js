import { describe, expect, test } from 'vitest';
import { bereinigen, DATEN_SAMMLUNG, sentryOptionen } from './index.js';

describe('Sentry', () => {
  test('Optionen: jede Datensammlung aus, Release aus APP_VERSION, keine Breadcrumbs', () => {
    const o = sentryOptionen({ SENTRY_DSN: 'http://k@sentry.example/1', APP_VERSION: 'abc123' });
    expect(o.dataCollection).toBe(DATEN_SAMMLUNG);
    expect(o.release).toBe('abc123');
    expect(o.maxBreadcrumbs).toBe(0);
    expect(o.integrations).toEqual([]);
    expect(sentryOptionen({}, { beenden: true }).integrations.map((i) => i.name)).toEqual(['OnUnhandledRejection']);
    // Keine Sammlung darf an sein: true oder eine nicht leere Liste wäre ein Datenabfluss
    const an = Object.entries(DATEN_SAMMLUNG).filter(([, v]) =>
      v === true || (Array.isArray(v) && v.length > 0) || (typeof v === 'object' && !Array.isArray(v) && Object.values(v).includes(true)));
    expect(an).toEqual([]);
    // Alle Felder von DataCollection in SDK 11.23 (@sentry/core types/datacollection.d.ts) – bei SDK-Updates
    // abgleichen: neue Felder stehen standardmäßig auf „an“
    expect(Object.keys(DATEN_SAMMLUNG).sort()).toEqual([
      'cookies', 'databaseQueryData', 'genAI', 'graphQL', 'httpBodies', 'httpHeaders', 'mcp', 'queues',
      'stackFrameVariables', 'urlQueryParams', 'userInfo',
    ]);
  });

  test('bereinigen entfernt Anfrage-Details, Nutzer, Breadcrumbs und Frame-Variablen', () => {
    const event = {
      exception: { values: [{ type: 'Error', value: 'Embeddings: HTTP 500', stacktrace: { frames: [{ function: 'f', vars: { daten: 'Dateiinhalt' } }] } }] },
      request: { url: '/x', cookies: { a: 'b' }, headers: { authorization: 'Bearer x' }, data: 'geheim', query_string: 'token=x' },
      user: { email: 'a@b.de' },
      breadcrumbs: [{ data: { url: 'http://kong:8000/storage/v1/object/sign/sources/x?token=y' } }],
    };
    expect(bereinigen(event)).toEqual({
      exception: { values: [{ type: 'Error', value: 'Embeddings: HTTP 500', stacktrace: { frames: [{ function: 'f' }] } }] },
      request: { url: '/x' },
    });
  });
});
