// Hilfsskript für smoke.sh: Session im curl-Cookie-Jar als abgelaufen markieren bzw. prüfen, ob sie erneuert wurde.
//   node scripts/session-ablaufen.mjs ablaufen <jar>      → expires_at der Supabase-Session in die Vergangenheit
//   node scripts/session-ablaufen.mjs bald     <jar>      → expires_at in 200 s (bald, aber noch gültig)
//   node scripts/session-ablaufen.mjs pruefen  <jar> [s]  → Exit 0, wenn die Session noch mindestens s Sekunden gilt
// Format des Cookies (@supabase/ssr): "base64-" + base64url(JSON), bei Überlänge auf <name>.0, <name>.1 … verteilt.
import { readFileSync, writeFileSync } from 'node:fs';

const [modus, jar] = process.argv.slice(2);
const NAME = 'sb-everlast-auth-token';
const zeilen = readFileSync(jar, 'utf8').split('\n');
const felder = (z) => z.split('\t'); // Netscape-Format: domain, flag, path, secure, expiry, name, value
const teil = (z) => {
  const name = felder(z)[5] ?? '';
  if (name === NAME) return 0;
  const m = name.match(/^sb-everlast-auth-token\.(\d+)$/);
  return m ? Number(m[1]) : -1;
};
const treffer = zeilen.filter((z) => teil(z) >= 0).sort((a, b) => teil(a) - teil(b));
if (treffer.length === 0) throw new Error('kein Session-Cookie im Jar');
const wert = treffer.map((z) => felder(z)[6]).join('');
const session = JSON.parse(Buffer.from(wert.replace(/^base64-/, ''), 'base64url').toString('utf8'));
const jetzt = Math.floor(Date.now() / 1000);

if (modus === 'pruefen') {
  process.exit(session.expires_at > jetzt + Number(process.argv[4] ?? 0) ? 0 : 1);
} else if (modus === 'ablaufen' || modus === 'bald') {
  session.expires_at = modus === 'bald' ? jetzt + 200 : jetzt - 60;
  const neu = 'base64-' + Buffer.from(JSON.stringify(session)).toString('base64url');
  // Wie @supabase/ssr aufteilen (je 3180 Zeichen; ungeteilt, wenn es passt) – sonst lehnt curl zu große Cookies ab
  const stuecke = neu.match(/.{1,3180}/g);
  const vorlage = felder(treffer[0]);
  const cookies = stuecke.map((wert, i) => {
    const f = [...vorlage];
    f[5] = stuecke.length === 1 ? NAME : `${NAME}.${i}`;
    f[6] = wert;
    return f.join('\t');
  });
  const rest = zeilen.filter((z) => !treffer.includes(z) && z !== '');
  writeFileSync(jar, [...rest, ...cookies, ''].join('\n'));
} else {
  throw new Error('Modus: ablaufen | bald | pruefen');
}
