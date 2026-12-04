// Text in überlappende Abschnitte (Chunks) zerlegen, die Seitenzahl bleibt erhalten.
// Rein funktional – per Unit-Test geprüft.

export const CHUNK_ZEICHEN = 1000;
export const UEBERLAPPUNG = 150;

// seiten: [{ seite: Zahl | null, text }]  →  [{ seite, text }]
export function zerlegen(seiten, groesse = CHUNK_ZEICHEN, ueberlappung = UEBERLAPPUNG) {
  const chunks = [];
  for (const { seite, text } of seiten) {
    const t = text.replace(/\s+/g, ' ').trim();
    let start = 0;
    while (start < t.length) {
      let ende = Math.min(start + groesse, t.length);
      // Am Wortende schneiden, wenn das nicht zu viel verschenkt
      if (ende < t.length) {
        const leer = t.lastIndexOf(' ', ende);
        if (leer > start + groesse / 2) ende = leer;
      }
      chunks.push({ seite, text: t.slice(start, ende).trim() });
      if (ende >= t.length) break;
      // Nächster Abschnitt beginnt etwas vorher (Kontext über die Grenze), an einem Wortanfang
      let naechster = Math.max(ende - ueberlappung, start + 1);
      const leer = t.indexOf(' ', naechster);
      if (leer !== -1 && leer < ende) naechster = leer + 1;
      start = naechster;
    }
  }
  return chunks.filter((c) => c.text);
}
