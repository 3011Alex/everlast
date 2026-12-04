// Kopfzeile der angemeldeten Seiten: Marke, Brotkrumen, Konto. Abmelden bleibt ein POST (CSRF-Prüfung per Origin).
export default function Kopf({ email, titel }) {
  return (
    <header className="kopf">
      <nav className="krumen" aria-label="Brotkrumen">
        <a className="marke" href="/">everlast</a>
        <ol>
          <li>{titel ? <a href="/">Notebooks</a> : <span aria-current="page">Notebooks</span>}</li>
          {titel && <li><span aria-current="page">{titel}</span></li>}
        </ol>
      </nav>
      <div className="konto">
        <span title={email}>{email}</span>
        <form method="post" action="/auth/logout"><button className="knopf-leise">Abmelden</button></form>
      </div>
    </header>
  );
}
