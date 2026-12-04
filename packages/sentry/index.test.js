import * as Sentry from '@sentry/node';
import { afterAll, describe, expect, test } from 'vitest';
import { bereinigen, sentryOptionen } from './index.js';

// Alle Blätter eines Objekts als [Pfad, Wert]
const blaetter = (o, pfad = '') => Object.entries(o).flatMap(([k, v]) =>
  v !== null && typeof v === 'object' && !Array.isArray(v) ? blaetter(v, `${pfad}${k}.`) : [[`${pfad}${k}`, v]]);

describe('Sentry', () => {
  afterAll(() => Sentry.close(0));

  test('SDK mit unseren Optionen: keine einzige Datensammlung an', () => {
    // Verhalten statt Schlüsselliste: Das SDK löst seine Standardwerte selbst auf – kommt mit einem Update ein neues
    // Feld mit Standard „an“ hinzu, fällt es hier auf
    const gesendet = [];
    Sentry.init({
      ...sentryOptionen({ SENTRY_DSN: 'http://k@sentry.example/1', APP_VERSION: 'abc123' }),
      transport: () => ({ send: async (e) => { gesendet.push(e); return {}; }, flush: async () => true }),
    });
    const optionen = Sentry.getClient().getDataCollectionOptions();
    const an = blaetter(optionen).filter(([pfad, v]) =>
      pfad !== 'frameContextLines' && v !== false && !(Array.isArray(v) && v.length === 0));
    expect(an).toEqual([]);
    expect(Sentry.getClient().getOptions().release).toBe('abc123');
    expect(Sentry.getClient().getOptions().maxBreadcrumbs).toBe(0);
  });

  test('Integrationen: strikter Abbruch bei unbehandelter Ablehnung nur auf Wunsch (Worker)', () => {
    expect(sentryOptionen({}).integrations).toEqual([]);
    expect(sentryOptionen({}, { beenden: true }).integrations.map((i) => i.name)).toEqual(['OnUnhandledRejection']);
  });

  test('bereinigen entfernt Anfrage-Details, Query, Nutzer, Breadcrumbs und Frame-Variablen', () => {
    const event = {
      exception: { values: [{ type: 'Error', value: 'Embeddings: HTTP 500', stacktrace: { frames: [{ function: 'f', vars: { daten: 'Dateiinhalt' } }] } }] },
      request: { url: '/x?token=y', env: { REMOTE_ADDR: '1.2.3.4' }, cookies: { a: 'b' }, headers: { authorization: 'Bearer x' }, data: 'geheim', query_string: 'token=y' },
      user: { email: 'a@b.de' },
      breadcrumbs: [{ data: { url: 'http://kong:8000/storage/v1/object/sign/sources/x?token=y' } }],
    };
    expect(bereinigen(event)).toEqual({
      exception: { values: [{ type: 'Error', value: 'Embeddings: HTTP 500', stacktrace: { frames: [{ function: 'f' }] } }] },
      request: { url: '/x' },
    });
  });
});
