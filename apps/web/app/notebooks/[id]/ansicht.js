'use client';

import { useState } from 'react';

// Handy: Quellen ODER Chat. Nur Sichtbarkeit per CSS – der Chat bleibt montiert, eine laufende Antwort bricht beim
// Umschalten nicht ab. Die Wahl steht in ?ansicht=, damit sie den Meta-Refresh während der Verarbeitung übersteht.
// Auf dem Desktop ist der Umschalter ausgeblendet und beide Spalten sind sichtbar.
export default function Ansicht({ start, anzahlQuellen, children }) {
  const [ansicht, setAnsicht] = useState(start);

  function waehlen(neu) {
    setAnsicht(neu);
    const url = new URL(window.location.href);
    url.searchParams.set('ansicht', neu);
    window.history.replaceState(window.history.state, '', url);
  }

  return (
    <>
      <div className="umschalter" role="group" aria-label="Ansicht">
        <button type="button" aria-pressed={ansicht === 'quellen'} onClick={() => waehlen('quellen')}>
          Quellen · {anzahlQuellen}
        </button>
        <button type="button" aria-pressed={ansicht === 'chat'} onClick={() => waehlen('chat')}>Chat</button>
      </div>
      <div className="werkbank" data-ansicht={ansicht}>{children}</div>
    </>
  );
}
