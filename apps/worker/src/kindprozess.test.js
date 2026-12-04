import { execFileSync } from 'node:child_process';
import { expect, test } from 'vitest';
import { PARSER_ARGS } from './kindprozess.js';

test('Parser-Kindprozess: keine Umgebung des Workers, kein Netz, keine Prozesse', () => {
  const code = `
    const r = {};
    try { require('node:fs').readFileSync('/proc/' + process.ppid + '/environ'); r.environ = 'offen'; } catch (e) { r.environ = e.code; }
    try { require('node:child_process').execSync('true'); r.prozess = 'offen'; } catch (e) { r.prozess = e.code; }
    const s = require('node:net').connect(5432, '127.0.0.1');
    const ende = (wert) => { r.netz = wert; console.log(JSON.stringify(r)); process.exit(); };
    s.on('connect', () => ende('offen'));
    s.on('error', (e) => ende(e.code));`;
  const ausgabe = execFileSync(process.execPath, [...PARSER_ARGS, '-e', code], { env: {}, encoding: 'utf8' });
  expect(JSON.parse(ausgabe)).toEqual({ environ: 'ERR_ACCESS_DENIED', prozess: 'ERR_ACCESS_DENIED', netz: 'ERR_ACCESS_DENIED' });
});
