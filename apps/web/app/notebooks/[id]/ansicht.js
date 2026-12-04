'use client';

import { useState } from 'react';

// Handy: Quellen ODER Chat. Nur Sichtbarkeit per CSS – der Chat bleibt montiert, eine laufende Antwort bricht beim
// Umschalten nicht ab. Die Wahl steht in ?ansicht=, damit sie den Meta-Refresh während der Verarbeitung übersteht.
// Ohne JavaScript ist der Umschalter ein GET-Formular (lädt mit ?ansicht=). Auf dem Desktop ist er ausgeblendet.
export default function Ansicht({ start, anzahlQuellen, children }) {
  const [ansicht, setAnsicht] = useState(start);

  function waehlen(neu) {
    setAnsicht(neu);
    const url = new URL(window.location.href);
    url.searchParams.set('ansicht', neu);
    // loeschen hielte den Meta-Refresh an, fehler zwänge die Ansicht beim nächsten Laden zurück auf die Quellen
    url.searchParams.delete('loeschen');
    url.searchParams.delete('fehler');
    window.history.replaceState(window.history.state, '', url);
  }

  return (
    <>
      <form className="umschalter" method="get" role="group" aria-label="Ansicht">
        <button name="ansicht" value="quellen" aria-pressed={ansicht === 'quellen'}
          onClick={(e) => { e.preventDefault(); waehlen('quellen'); }}>
          Quellen · {anzahlQuellen}
        </button>
        <button name="ansicht" value="chat" aria-pressed={ansicht === 'chat'}
          onClick={(e) => { e.preventDefault(); waehlen('chat'); }}>Chat</button>
      </form>
      <div className="werkbank" data-ansicht={ansicht}>{children}</div>
    </>
  );
}
