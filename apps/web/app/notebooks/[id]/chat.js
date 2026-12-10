'use client';

import { useRouter } from 'next/navigation';
import { startTransition, useState } from 'react';
import { sseLesen } from '../../../lib/sse.js';

const MELDUNGEN = {
  401: 'Bitte neu anmelden.',
  404: 'Notebook nicht gefunden.',
  429: 'Es läuft bereits eine Frage.',
  503: 'Gerade ausgelastet – bitte gleich noch einmal.',
};

// Frage stellen und die Antwort live anzeigen. Gespeichert wird serverseitig; danach lädt der Verlauf neu.
// children: der gespeicherte Verlauf – die laufende Frage steht im selben Scrollbereich darunter.
// Die Antwort bleibt reiner Text (kein Markdown, keine Links): eine präparierte Quelle kann so nichts einbetten.
export default function Chat({ notebookId, children }) {
  const router = useRouter();
  const [frage, setFrage] = useState('');
  const [gestellt, setGestellt] = useState('');
  const [antwort, setAntwort] = useState('');
  const [laeuft, setLaeuft] = useState(false);
  const [fehler, setFehler] = useState(null);
  const [ansage, setAnsage] = useState('');
  const [wartet, setWartet] = useState(false);

  async function absenden(e) {
    e.preventDefault();
    setGestellt(frage);
    setAntwort('');
    setFehler(null);
    setWartet(false);
    setLaeuft(true);
    setAnsage('Antwort läuft …');
    let fertig = false;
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
        if (event === 'wartet') setWartet(true);
        if (event === 'delta') {
          setWartet(false);
          setAntwort((a) => a + daten.text);
        }
        if (event === 'fehler') {
          ende = true;
          setFehler(daten.meldung);
        }
        if (event === 'fertig') {
          ende = true;
          fertig = true;
          setFrage('');
          setAnsage('Antwort fertig.');
          // Erst leeren, wenn der neu geladene Verlauf da ist – sonst verschwindet die Antwort kurz
          startTransition(() => {
            router.refresh();
            setGestellt('');
            setAntwort('');
          });
        }
      }
      if (!ende) setFehler('Verbindung unterbrochen – die Antwort wurde nicht gespeichert.');
    } catch {
      setFehler('Verbindung unterbrochen.');
    } finally {
      setLaeuft(false);
      setWartet(false);
      if (!fertig) setAnsage(''); // sonst wird „Antwort läuft …“ bei der nächsten Frage nicht erneut angesagt
    }
  }

  return (
    <>
      <div className="verlauf">
        <div className="verlauf-inhalt">
          {children}
          {gestellt && <p className="blase frage">{gestellt}</p>}
          {gestellt && (laeuft || antwort) && <p className="blase antwort">{antwort || '…'}</p>}
        </div>
      </div>
      {wartet && (
        <p className="warte-hinweis" role="status">
          Deine Frage wartet beim Sprachmodell oder wird vorbereitet – das kann einige Minuten dauern. Bitte dieses
          Fenster offen lassen.
        </p>
      )}
      {fehler && <p className="meldung" role="alert">{fehler}</p>}
      <p className="nur-vorlesen" aria-live="polite">{ansage}</p>
      <form className="eingabe" onSubmit={absenden}>
        <label htmlFor="frage" className="nur-vorlesen">Frage zu deinen Quellen</label>
        <textarea id="frage" name="frage" required maxLength={2000} rows={2} value={frage} placeholder="Frage zu deinen Quellen …"
          onChange={(e) => setFrage(e.target.value)} disabled={laeuft} />
        <button className="knopf" disabled={laeuft || !frage.trim()}>{laeuft ? 'Läuft …' : 'Fragen'}</button>
      </form>
    </>
  );
}
