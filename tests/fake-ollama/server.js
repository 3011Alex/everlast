// Fake-Ollama für CI und Tests: dieselbe HTTP-API wie Ollama (/api/embed, /api/chat), aber ohne Modell.
// - Embeddings sind deterministisch: gehashte Wörter in 1024 Dimensionen, normiert. Texte mit gleichen Wörtern
//   liegen nah beieinander – die Vektorsuche liefert also nachvollziehbare Treffer.
// - Chat antwortet mit dem Anfang des ersten Quellenabschnitts und zitiert ihn als [1].
// - Mit „format“ (strukturierte Ausgabe, Präsentation): drei Folien, jede mit dem Anfang von Quelle [1].
// Keine Abhängigkeiten; Start: node server.js (Port 11434 wie Ollama).
import { createServer } from 'node:http';

const DIM = 1024;
// Optional: Rechenzeit je Eingabetext wie bei einem entfernten Embedding-Modell (Messung in docs/scaling.md)
const LATENZ_MS = Number(process.env.FAKE_EMBED_LATENZ_MS ?? 0);
// Optional: Chat-Antwort erst nach dieser Zeit beginnen (wie eine Warteschlange, die die Header zurückhält)
const CHAT_WARTEN_MS = Number(process.env.FAKE_CHAT_WARTEN_MS ?? 0);

function fnv1a(text) {
  let h = 0x811c9dc5;
  for (const c of new TextEncoder().encode(text)) {
    h ^= c;
    h = Math.imul(h, 0x01000193) >>> 0;
  }
  return h;
}

export function embed(text) {
  const v = new Array(DIM).fill(0);
  for (const wort of String(text).toLowerCase().match(/[\p{L}\p{N}]+/gu) ?? []) {
    const h = fnv1a(wort);
    v[h % DIM] += h & 0x80000000 ? -1 : 1;
  }
  const norm = Math.hypot(...v);
  if (norm === 0) v[0] = 1;
  return norm === 0 ? v : v.map((x) => x / norm);
}

// Antwort: Anfang des Abschnitts „[1] …“ aus dem Kontext, sonst ein fester Satz
export function antwort(messages) {
  const text = messages.map((m) => m.content).join('\n');
  const m = text.match(/\[1\][^\n]*\n([\s\S]*?)(?:\n\[2\]|\n<\/quellen>|$)/);
  return m ? `Laut Quelle [1]: ${m[1].trim().slice(0, 200)}` : 'Dazu finde ich nichts in den Quellen.';
}

// Präsentation: drei Folien aus dem Anfang von Quelle [1] (nur die Nutzernachricht: der System-Prompt enthält ein
// Beispiel mit [1])
export function praesentation(messages) {
  const text = messages.at(-1)?.content ?? '';
  const m = text.match(/\[1\][^\n]*\n([^\n]*)/);
  const satz = m ? m[1].trim().slice(0, 200) : 'Keine Quellen.';
  return {
    titel: 'Überblick',
    folien: ['Einstieg', 'Kern', 'Fazit'].map((titel) => ({ titel, punkte: [{ text: satz, quellen: [1] }] })),
  };
}

async function json(req) {
  let body = '';
  for await (const teil of req) body += teil;
  return JSON.parse(body || '{}');
}

const server = createServer(async (req, res) => {
  try {
    if (req.method === 'GET' && (req.url === '/' || req.url === '/api/tags')) {
      res.writeHead(200, { 'Content-Type': 'application/json' });
      return res.end(JSON.stringify({ models: [{ name: 'fake' }] }));
    }
    if (req.method === 'POST' && req.url === '/api/embed') {
      const { model, input } = await json(req);
      const liste = Array.isArray(input) ? input : [input];
      if (LATENZ_MS > 0) await new Promise((fertig) => setTimeout(fertig, LATENZ_MS * liste.length));
      res.writeHead(200, { 'Content-Type': 'application/json' });
      return res.end(JSON.stringify({ model, embeddings: liste.map(embed) }));
    }
    if (req.method === 'POST' && req.url === '/api/chat') {
      const { model, messages = [], stream = true, format } = await json(req);
      const text = format ? JSON.stringify(praesentation(messages)) : antwort(messages);
      if (CHAT_WARTEN_MS > 0) await new Promise((r) => setTimeout(r, CHAT_WARTEN_MS));
      if (!stream) {
        res.writeHead(200, { 'Content-Type': 'application/json' });
        return res.end(JSON.stringify({ model, message: { role: 'assistant', content: text }, done: true, done_reason: 'stop' }));
      }
      res.writeHead(200, { 'Content-Type': 'application/x-ndjson' });
      for (const stueck of text.match(/.{1,12}/gs)) {
        res.write(JSON.stringify({ model, message: { role: 'assistant', content: stueck }, done: false }) + '\n');
        await new Promise((r) => setTimeout(r, 20));
      }
      return res.end(JSON.stringify({ model, message: { role: 'assistant', content: '' }, done: true, done_reason: 'stop' }) + '\n');
    }
    res.writeHead(404).end();
  } catch {
    res.writeHead(400).end();
  }
});

if (import.meta.url === `file://${process.argv[1]}`) server.listen(Number(process.env.PORT ?? 11434), '0.0.0.0');
