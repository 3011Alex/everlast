import './stil.css';

export const metadata = { title: 'Everlast Notebook' };
export const viewport = { width: 'device-width', initialScale: 1, colorScheme: 'light' };

export default function Layout({ children }) {
  return (
    <html lang="de">
      <body>
        {children}
        {/* Sichtbarer Beleg für Blue/Green: welche Version in welcher Farbe antwortet */}
        <footer className="fuss">
          Version {process.env.APP_VERSION?.slice(0, 7) ?? 'dev'} · Farbe {process.env.APP_COLOR ?? 'dev'}
        </footer>
      </body>
    </html>
  );
}
