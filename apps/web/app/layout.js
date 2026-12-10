import './stil.css';

export const metadata = { title: 'Everlast Notebook' };
export const viewport = { width: 'device-width', initialScale: 1, colorScheme: 'light' };

export default function Layout({ children }) {
  return (
    <html lang="de">
      <body>{children}</body>
    </html>
  );
}
