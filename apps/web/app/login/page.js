export default async function Login({ searchParams }) {
  const { fehler } = await searchParams;
  return (
    <main>
      <h1>Anmelden</h1>
      {fehler && <p role="alert">E-Mail oder Passwort falsch.</p>}
      <form method="post" action="/auth/login">
        <input name="email" type="email" aria-label="E-Mail" placeholder="E-Mail" autoComplete="email" required />
        <input name="password" type="password" aria-label="Passwort" placeholder="Passwort"
          autoComplete="current-password" required />
        <button>Anmelden</button>
      </form>
    </main>
  );
}
