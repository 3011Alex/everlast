// Server-Sent Events: Format (Server) und Parser (Browser). Ohne Abhängigkeiten, auf beiden Seiten nutzbar.

export const sse = (event, daten) => `event: ${event}\ndata: ${JSON.stringify(daten)}\n\n`;

// Liest einen SSE-Strom (ReadableStream aus fetch) und liefert {event, daten}. Kommentare (": ping") überspringt
// er; ein Ereignis darf über Chunk-Grenzen verteilt ankommen.
export async function* sseLesen(body) {
  const dekoder = new TextDecoder();
  let rest = '';
  for await (const teil of body) {
    rest += dekoder.decode(teil, { stream: true });
    let ende;
    while ((ende = rest.indexOf('\n\n')) !== -1) {
      const block = rest.slice(0, ende);
      rest = rest.slice(ende + 2);
      let event = 'message';
      let daten = '';
      for (const zeile of block.split('\n')) {
        if (zeile.startsWith('event: ')) event = zeile.slice(7);
        else if (zeile.startsWith('data: ')) daten += zeile.slice(6);
      }
      if (daten) yield { event, daten: JSON.parse(daten) };
    }
  }
}
