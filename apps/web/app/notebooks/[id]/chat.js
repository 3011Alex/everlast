'use client';

import { useRouter } from 'next/navigation';
import { useState } from 'react';
import { sseLesen } from '../../../lib/sse.js';

const MELDUNGEN = {
  401: 'Bitte neu anmelden.',
  404: 'Notebook nicht gefunden.',
  429: 'Es läuft bereits eine Frage.',
  503: 'Gerade ausgelastet – bitte gleich noch einmal.',
};

// Frage stellen und die Antwort live anzeigen. Gespeichert wird serverseitig; danach lädt der Verlauf neu.
// Die Antwort bleibt reiner Text (kein Markdown, keine Links): eine präparierte Quelle kann so nichts einbetten.
export default function Chat({ notebookId }) {
  const router = useRouter();
  const [frage, setFrage] = useState('');
  const [antwort, setAntwort] = useState('');
  const [laeuft, setLaeuft] = useState(false);
  const [fehler, setFehler] = useState(null);

  async function absenden(e) {
    e.preventDefault();
    setAntwort('');
    setFehler(null);
    setLaeuft(true);
    try {
      const res = await fetch('/api/chat', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ notebook_id: notebookId, frage }),
      });
      if (!res.ok) {
        setFehler(MELDUNGEN[res.status] ?? 'Das hat nicht geklappt.');
        return;
      }
      let ende = false;
      for await (const { event, daten } of sseLesen(res.body)) {
        if (event === 'delta') setAntwort((a) => a + daten.text);
        if (event === 'fehler') {
          ende = true;
          setFehler(daten.meldung);
        }
        if (event === 'fertig') {
          ende = true;
          setFrage('');
          setAntwort('');
          router.refresh();
        }
      }
      if (!ende) setFehler('Verbindung unterbrochen – die Antwort wurde nicht gespeichert.');
    } catch {
      setFehler('Verbindung unterbrochen.');
    } finally {
      setLaeuft(false);
    }
  }

  return (
    <form onSubmit={absenden}>
      <textarea name="frage" aria-label="Frage" required maxLength={2000} rows={3} value={frage}
        onChange={(e) => setFrage(e.target.value)} disabled={laeuft} />
      <button disabled={laeuft || !frage.trim()}>{laeuft ? 'Antwort läuft …' : 'Fragen'}</button>
      {antwort && <p aria-live="polite" style={{ whiteSpace: 'pre-wrap' }}>{antwort}</p>}
      {fehler && <p role="alert">{fehler}</p>}
    </form>
  );
}
