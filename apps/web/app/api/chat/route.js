import { fehlerMelden } from '@everlast/sentry';
import { K, MAX_FRAGE, NUM_CTX, NUM_PREDICT, ollamaText, promptBauen, VERLAUF, zitateAuswerten } from '../../../lib/chat.js';
import { sse } from '../../../lib/sse.js';
import { fremdeHerkunft, supabase, UUID } from '../../../lib/supabase.js';

// Chat mit den Quellen eines Notebooks (RAG): Frage einbetten → ähnlichste Abschnitte (match_chunks, RLS) →
// Antwort des Sprachmodells als Server-Sent Events. Alles läuft mit dem Token des Nutzers; gespeichert werden
// Frage und Antwort nur, wenn die Antwort vollständig ist. Ereignisse: delta {text}, quellen [...], fertig {}, fehler {meldung}.
export const dynamic = 'force-dynamic';

const MAX_KOERPER = 8 * 1024;
const LAUFZEIT_MS = 180_000;
const KEINE_QUELLEN = 'Dieses Notebook hat noch keine verarbeiteten Quellen. Lade zuerst eine Quelle hoch.';

// Ollama auf der CPU arbeitet ohnehin nacheinander: je Instanz ein Stream pro Nutzer und zwei insgesamt (Näherung,
// gilt pro Container; ein Kontingent über alle Instanzen gehört in der Cloud an den Rand, z. B. Cloudflare)
const laufend = new Set();
const MAX_GLEICHZEITIG = 2;

const text = (status, inhalt) => new Response(inhalt, { status, headers: { 'Content-Type': 'text/plain; charset=utf-8' } });
const log = (ereignis, daten = {}) => console.log(JSON.stringify({ zeit: new Date().toISOString(), ereignis, ...daten }));

// Body mit Grenze lesen – auch ohne Content-Length (chunked)
async function koerperLesen(request) {
  const teile = [];
  let groesse = 0;
  for await (const teil of request.body ?? []) {
    groesse += teil.length;
    if (groesse > MAX_KOERPER) return null;
    teile.push(teil);
  }
  return Buffer.concat(teile).toString('utf8');
}

// Embedding mit genau dem Modell und Server, mit dem der Worker die Abschnitte eingebettet hat (EMBED_*: für beide
// Farben gleich, vom Stack gesetzt – nicht blue/green, sonst verglichen Frage und Abschnitte verschiedene Modelle)
async function einbetten(frage, signal) {
  const res = await fetch(`${process.env.EMBED_BASE_URL}/api/embed`, {
    method: 'POST',
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify({ model: process.env.EMBED_MODEL, input: [frage] }),
    signal,
  });
  if (!res.ok) throw new Error(`Embedding: HTTP ${res.status}`);
  const vektor = (await res.json()).embeddings?.[0];
  if (vektor?.length !== 1024) throw new Error('Embedding: unerwartete Dimension');
  return `[${vektor.join(',')}]`;
}

export async function POST(request) {
  if (fremdeHerkunft(request)) return text(403, 'Fremde Herkunft');
  // Nur JSON: einfache Cross-Site-Formulare (form-urlencoded, text/plain) scheiden damit zusätzlich aus
  if (!(request.headers.get('content-type') ?? '').startsWith('application/json')) return text(415, 'Nur JSON');
  const roh = await koerperLesen(request);
  if (roh === null) return text(413, 'Anfrage zu groß');
  let eingabe;
  try {
    eingabe = JSON.parse(roh);
  } catch {
    return text(400, 'Ungültiges JSON');
  }
  const notebookId = eingabe?.notebook_id;
  const frage = typeof eingabe?.frage === 'string' ? eingabe.frage.trim() : '';
  if (!UUID.test(notebookId ?? '') || !frage || frage.length > MAX_FRAGE) return text(400, 'Ungültige Frage');

  const sb = await supabase();
  const { data: { user } } = await sb.auth.getUser();
  if (!user) return text(401, 'Nicht angemeldet');
  const { data: notebook } = await sb.from('notebooks').select('id').eq('id', notebookId).maybeSingle();
  if (!notebook) return text(404, 'Unbekanntes Notebook');
  // Prüfen und reservieren ohne await dazwischen – sonst kämen parallele Anfragen alle durch
  if (laufend.has(user.id)) return text(429, 'Es läuft bereits eine Frage');
  if (laufend.size >= MAX_GLEICHZEITIG) return text(503, 'Ausgelastet, bitte gleich noch einmal');
  laufend.add(user.id);

  // Läuft das Token während des Streams ab, würde der Client es erst beim Speichern erneuern – dann lassen sich
  // keine Cookies mehr setzen, und das rotierte Refresh-Token ginge verloren (Abmeldung). Deshalb jetzt erneuern.
  try {
    const { data: { session } } = await sb.auth.getSession();
    if (session && session.expires_at * 1000 - Date.now() < 5 * 60_000) {
      const { error } = await sb.auth.refreshSession();
      if (error) throw error;
    }
  } catch (e) {
    laufend.delete(user.id);
    // Auth kurz nicht erreichbar: Session bleibt gültig – kein „Bitte neu anmelden“
    if (e?.name === 'AuthRetryableFetchError' || e?.status >= 500) return text(503, 'Anmeldedienst nicht erreichbar');
    return text(401, 'Sitzung abgelaufen');
  }

  const abbruch = new AbortController();
  const zeit = setTimeout(() => abbruch.abort(new Error('Zeitlimit')), LAUFZEIT_MS);
  request.signal?.addEventListener('abort', () => abbruch.abort(new Error('Client weg')));
  const kodierer = new TextEncoder();

  const strom = new ReadableStream({
    async start(ctrl) {
      const senden = (roh) => {
        try {
          ctrl.enqueue(kodierer.encode(roh));
        } catch {
          // Client ist weg
        }
      };
      // Bis das erste Token kommt, kann ein Modell auf der CPU lange rechnen: Kommentar hält die Verbindung offen
      const ping = setInterval(() => senden(': ping\n\n'), 15_000);
      const beginn = new Date();
      try {
        // Verlauf VOR dem Speichern der neuen Frage laden (sonst stünde sie doppelt im Prompt)
        const { data: verlaufNeu } = await sb.from('messages').select('role, content')
          .eq('notebook_id', notebookId).order('created_at', { ascending: false }).limit(VERLAUF)
          .abortSignal(abbruch.signal);
        const verlauf = (verlaufNeu ?? []).reverse();

        const vektor = await einbetten(frage, abbruch.signal);
        const { data: treffer, error } = await sb
          .rpc('match_chunks', { p_notebook_id: notebookId, p_embedding: vektor, p_k: K })
          .abortSignal(abbruch.signal);
        if (error) throw new Error(`match_chunks: ${error.message}`);

        let antwort = '';
        const titel = new Map();
        if (treffer.length === 0) {
          antwort = KEINE_QUELLEN;
          senden(sse('delta', { text: antwort }));
        } else {
          const ids = [...new Set(treffer.map((t) => t.source_id))];
          const { data: quellen } = await sb.from('sources').select('id, title').in('id', ids).abortSignal(abbruch.signal);
          for (const q of quellen ?? []) titel.set(q.id, q.title);
          const res = await fetch(`${process.env.LLM_BASE_URL}/api/chat`, {
            method: 'POST',
            headers: { 'Content-Type': 'application/json' },
            body: JSON.stringify({
              model: process.env.CHAT_MODEL,
              messages: promptBauen({ frage, treffer, titel, verlauf }),
              stream: true,
              think: false,
              options: { temperature: 0.2, num_ctx: NUM_CTX, num_predict: NUM_PREDICT },
            }),
            signal: abbruch.signal,
          });
          if (!res.ok) throw new Error(`LLM: HTTP ${res.status}`);
          for await (const stueck of ollamaText(res.body)) {
            antwort += stueck;
            senden(sse('delta', { text: stueck }));
          }
        }
        antwort = antwort.trim().slice(0, 20_000);
        if (!antwort) throw new Error('LLM: leere Antwort');

        const zitate = zitateAuswerten(antwort, treffer, titel);
        // Mehrzeilen-Insert: PostgREST setzt fehlende Spalten auf null statt auf den Default – citations explizit
        const { error: speicherFehler } = await sb.from('messages').insert([
          { notebook_id: notebookId, role: 'user', content: frage, citations: [], created_at: beginn.toISOString() },
          { notebook_id: notebookId, role: 'assistant', content: antwort, citations: zitate, created_at: new Date().toISOString() },
        ]).abortSignal(abbruch.signal);
        if (speicherFehler) throw new Error(`Speichern: ${speicherFehler.message}`);
        senden(sse('quellen', zitate));
        senden(sse('fertig', {}));
        log('chat_fertig', { dauer_ms: Date.now() - beginn, treffer: treffer.length, zitate: zitate.length });
      } catch (e) {
        log('chat_fehler', { fehler: abbruch.signal.aborted ? String(abbruch.signal.reason?.message) : e.message });
        // Abbruch durch den Client oder das Zeitlimit ist normaler Betrieb, kein Fehlerbericht
        if (!abbruch.signal.aborted) fehlerMelden(e, { route: '/api/chat' });
        senden(sse('fehler', { meldung: abbruch.signal.aborted ? 'Zeitlimit überschritten' : 'Antwort nicht möglich' }));
      } finally {
        clearInterval(ping);
        clearTimeout(zeit);
        laufend.delete(user.id);
        try {
          ctrl.close();
        } catch {
          // schon geschlossen
        }
      }
    },
    cancel() {
      abbruch.abort(new Error('Client weg'));
    },
  });

  return new Response(strom, {
    headers: {
      'Content-Type': 'text/event-stream; charset=utf-8',
      // Kein Puffern und keine Kompression unterwegs: sonst kommen die Ereignisse erst am Ende an
      'Cache-Control': 'no-cache, no-transform',
      'X-Accel-Buffering': 'no',
    },
  });
}
