'use client';

// „Als PDF speichern“: Druckdialog des Browsers (Ziel „Als PDF speichern“). Das Druck-CSS zeigt alle Folien,
// eine je Seite, im Querformat. Ohne JavaScript bleibt Strg+P.
export default function Drucken() {
  return <button type="button" className="knopf-leise" onClick={() => window.print()}>Als PDF speichern</button>;
}
