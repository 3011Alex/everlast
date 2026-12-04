import { assertEquals, assertMatch } from '@std/assert';
import { erkenneTyp, sha256, sichererName, speicherPfad, titel } from './pruefung.ts';

const bytes = (s: string) => new TextEncoder().encode(s);
// Muster des CHECK auf sources.storage_path
const PFAD = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\/[A-Za-z0-9][A-Za-z0-9._-]{0,200}$/;

Deno.test('PDF wird am Inhalt erkannt, nicht an der Endung', () => {
  assertEquals(erkenneTyp(bytes('%PDF-1.7\n...'), 'harmlos.txt'), 'application/pdf');
});

Deno.test('Text und Markdown: gültiges UTF-8, Markdown nur über die Endung', () => {
  assertEquals(erkenneTyp(bytes('Grüße aus Köln'), 'notiz.txt'), 'text/plain');
  assertEquals(erkenneTyp(bytes('# Titel'), 'notiz.md'), 'text/markdown');
  assertEquals(erkenneTyp(bytes('# Titel'), 'notiz'), 'text/plain');
});

Deno.test('Binärdaten werden abgewiesen', () => {
  assertEquals(erkenneTyp(new Uint8Array([0x4d, 0x5a, 0x90, 0x00]), 'programm.pdf'), null); // NUL-Byte
  assertEquals(erkenneTyp(new Uint8Array([0xff, 0xfe, 0x41]), 'kaputt.txt'), null); // kein UTF-8
  assertEquals(erkenneTyp(bytes('%PDF'), 'kurz.pdf'), 'text/plain'); // zu kurz für PDF, aber gültiger Text
});

Deno.test('Dateinamen werden für den Storage-Pfad bereinigt', () => {
  assertEquals(sichererName('Bericht über Ärger.pdf'), 'Bericht_uber_Arger.pdf');
  assertEquals(sichererName('../../etc/passwd'), 'etc_passwd');
  assertEquals(sichererName('...'), 'datei');
  assertEquals(sichererName('a'.repeat(400)).length, 150);
  const uid = '11111111-2222-3333-4444-555555555555';
  for (const name of ['x.pdf', '../a', '….md', ' leer .txt', 'a'.repeat(400), '日本語.txt']) {
    const pfad = speicherPfad(uid, crypto.randomUUID(), name);
    assertMatch(pfad, PFAD);
    assertEquals(pfad.includes('..'), false);
  }
});

Deno.test('Titel: Wunsch, sonst Dateiname, begrenzt', () => {
  assertEquals(titel('  Mein Titel ', 'x.pdf'), 'Mein Titel');
  assertEquals(titel(null, 'x.pdf'), 'x.pdf');
  assertEquals(titel('', ''), 'Unbenannte Quelle');
  assertEquals(titel('t'.repeat(500), 'x').length, 300);
});

Deno.test('sha256 als Hex', async () => {
  assertEquals(await sha256(bytes('abc')), 'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad');
});
