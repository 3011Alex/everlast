export default async function Login({ searchParams }) {
  const { fehler } = await searchParams;
  return (
    <main className="anmelden">
      <p className="marke">everlast</p>
      <h1>Anmelden</h1>
      {fehler && <p className="meldung" role="alert">E-Mail oder Passwort falsch.</p>}
      <form method="post" action="/auth/login">
        <label>E-Mail
          <input name="email" type="email" autoComplete="email" required />
        </label>
        <label>Passwort
          <input name="password" type="password" autoComplete="current-password" required />
        </label>
        <button className="knopf">Anmelden</button>
      </form>
    </main>
  );
}
