// Startargumente des Parser-Kindprozesses. Node-Permission-Model: nur den Worker-Code und die Abhängigkeiten lesen
// (pnpm verlinkt: realer Pfad bis node_modules), kein Netz, keine weiteren Prozesse. Eltern- und Kindprozess laufen
// unter derselben UID – ohne diese Sperre könnte der Parser /proc/<worker>/environ (DB-Passwort) lesen.
import { realpathSync } from 'node:fs';
import { fileURLToPath } from 'node:url';

const unpdf = realpathSync(fileURLToPath(import.meta.resolve('unpdf')));
const LESBAR = [
  fileURLToPath(new URL('..', import.meta.url)),
  unpdf.slice(0, unpdf.indexOf('/node_modules/') + '/node_modules'.length),
];

export const PARSER_ARGS = ['--permission', ...LESBAR.map((p) => `--allow-fs-read=${p}`), '--max-old-space-size=384'];
