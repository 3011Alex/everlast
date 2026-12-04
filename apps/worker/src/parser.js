// Kindprozess: liest EIN Dokument und gibt nur Text + Seitennummern zurück.
// Läuft getrennt vom Worker (eigener Prozess, leere Umgebung, begrenzter Speicher, Node-Permission-Model: nur den
// eigenen Code lesen, kein Netz, keine Prozesse; bei Zeitüberschreitung hart beendet). Das versperrt einem
// präparierten PDF die direkten Wege zu DB-Passwort, Datenbank und Queue, und eine Endlosschleife blockiert den
// Worker nicht. Das Permission Model ist laut Node-Doku keine Sicherheitsgrenze gegen Schadcode (ADR 0005).
import { extractText, getDocumentProxy } from 'unpdf';

const MAX_SEITEN = 500;

process.once('message', async ({ typ, daten }) => {
  try {
    let seiten;
    if (typ === 'application/pdf') {
      // Kein eval im Parser (Schutz gegen Angriffe über Schriften, vgl. CVE-2024-4367), keine Schriften laden
      const pdf = await getDocumentProxy(new Uint8Array(daten), { isEvalSupported: false, disableFontFace: true });
      if (pdf.numPages > MAX_SEITEN) throw new Error(`mehr als ${MAX_SEITEN} Seiten`);
      const { text } = await extractText(pdf, { mergePages: false });
      seiten = text.map((t, i) => ({ seite: i + 1, text: t }));
    } else {
      seiten = [{ seite: null, text: new TextDecoder().decode(daten) }];
    }
    process.send({ seiten }, () => process.exit(0));
  } catch (e) {
    process.send({ fehler: e instanceof Error ? e.message : String(e) }, () => process.exit(1));
  }
});
