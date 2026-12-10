import { Agent, fetch } from 'undici';

// Aufrufe an das Sprachmodell (Ollama-API). Live liegt davor eine Warteschlange, die die Antwort-Header erst schickt,
// wenn die Anfrage dran ist – das kann Minuten dauern. Nodes fetch gibt nach 5 min ohne Header auf
// (headersTimeout); hier begrenzt deshalb allein das AbortSignal des Aufrufers die Dauer.
const ohneZeitgrenze = new Agent({ headersTimeout: 0, bodyTimeout: 0 });

export function llmAnfrage(url, daten, signal) {
  return fetch(url, {
    method: 'POST',
    // Vorrang in der Warteschlange: Hier wartet ein Mensch auf die Antwort (ohne Warteschlange wirkungslos)
    headers: { 'Content-Type': 'application/json', 'X-Ampel-Vorrang': '1' },
    body: JSON.stringify(daten),
    signal,
    dispatcher: ohneZeitgrenze,
  });
}
