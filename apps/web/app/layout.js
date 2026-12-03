export const metadata = { title: 'Everlast Notebook' };

const stil = `
  :root { color-scheme: light dark; font-family: system-ui, sans-serif; }
  body { margin: 0 auto; max-width: 40rem; padding: 1.5rem 1rem; line-height: 1.5; }
  *, *::before, *::after { box-sizing: border-box; }
  form { display: grid; gap: .5rem; margin: 1rem 0; }
  input { width: 100%; min-width: 0; padding: .5rem; font: inherit; }
  button { justify-self: start; padding: .5rem 1rem; font: inherit; cursor: pointer; }
  footer { margin-top: 2rem; font-size: .8rem; opacity: .7; }
`;

export default function Layout({ children }) {
  return (
    <html lang="de">
      <body>
        <style>{stil}</style>
        {children}
        <footer>
          Version {process.env.APP_VERSION?.slice(0, 7) ?? 'dev'} · Farbe {process.env.APP_COLOR ?? 'dev'}
        </footer>
      </body>
    </html>
  );
}
