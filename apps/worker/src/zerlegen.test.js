import { describe, expect, test } from 'vitest';
import { zerlegen } from './zerlegen.js';

describe('zerlegen', () => {
  test('kurzer Text bleibt ein Abschnitt, Leerraum wird vereinheitlicht', () => {
    expect(zerlegen([{ seite: null, text: '  Hallo\n\n  Welt  ' }])).toEqual([{ seite: null, text: 'Hallo Welt' }]);
  });

  test('leere Seiten ergeben keine Abschnitte', () => {
    expect(zerlegen([{ seite: 1, text: '   ' }, { seite: 2, text: '' }])).toEqual([]);
  });

  test('langer Text: begrenzte Länge, Überlappung, Schnitt an Wortgrenzen, nichts geht verloren', () => {
    const woerter = Array.from({ length: 600 }, (_, i) => `wort${i}`);
    const chunks = zerlegen([{ seite: 3, text: woerter.join(' ') }], 1000, 150);
    expect(chunks.length).toBeGreaterThan(3);
    for (const c of chunks) {
      expect(c.text.length).toBeLessThanOrEqual(1000);
      expect(c.seite).toBe(3);
      // keine abgeschnittenen Wörter
      for (const w of c.text.split(' ')) expect(w).toMatch(/^wort\d+$/);
    }
    // Überlappung: jeder Abschnitt beginnt mit einem Wort, das schon im vorigen stand
    for (let i = 1; i < chunks.length; i++) {
      expect(chunks[i - 1].text.split(' ')).toContain(chunks[i].text.split(' ')[0]);
    }
    const gesehen = new Set(chunks.flatMap((c) => c.text.split(' ')));
    expect(gesehen.size).toBe(600);
  });

  test('Text ohne Leerzeichen wird hart geschnitten und endet trotzdem', () => {
    const chunks = zerlegen([{ seite: null, text: 'x'.repeat(2500) }], 1000, 150);
    expect(chunks.map((c) => c.text.length)).toEqual([1000, 1000, 800]);
  });

  test('Seitenzahlen bleiben je Seite erhalten', () => {
    const chunks = zerlegen([{ seite: 1, text: 'eins' }, { seite: 2, text: 'zwei' }]);
    expect(chunks).toEqual([{ seite: 1, text: 'eins' }, { seite: 2, text: 'zwei' }]);
  });
});
