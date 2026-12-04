// Reine Prüf-Funktionen der Edge Function register-source (ohne Netz, per `deno test` geprüft).

export const MAX_BYTES = 20 * 1024 * 1024;

export type Typ = 'application/pdf' | 'text/plain' | 'text/markdown';

// Typ aus dem INHALT bestimmen – Dateiendung und Content-Type des Clients sind nicht vertrauenswürdig.
// PDF: Magic Bytes „%PDF-“. Text: gültiges UTF-8 ohne NUL-Bytes; Markdown nur zusätzlich an der Endung erkannt.
export function erkenneTyp(bytes: Uint8Array, dateiname: string): Typ | null {
  const kopf = new TextDecoder('latin1').decode(bytes.subarray(0, 5));
  if (kopf === '%PDF-') return 'application/pdf';
  if (bytes.includes(0)) return null;
  try {
    new TextDecoder('utf-8', { fatal: true }).decode(bytes);
  } catch {
    return null;
  }
  return /\.(md|markdown)$/i.test(dateiname) ? 'text/markdown' : 'text/plain';
}

// Dateiname für den Storage-Pfad: nur [A-Za-z0-9._-], kein „..“, beginnt alphanumerisch, begrenzte Länge.
// Passt zum CHECK auf sources.storage_path (<uuid>/<name>).
export function sichererName(dateiname: string): string {
  const name = dateiname
    .normalize('NFKD')
    .replace(/[̀-ͯ]/g, '')
    .replace(/[^A-Za-z0-9._-]+/g, '_')
    .replace(/\.{2,}/g, '.')
    .replace(/^[^A-Za-z0-9]+/, '')
    .slice(0, 150);
  return name || 'datei';
}

export function speicherPfad(nutzerId: string, id: string, dateiname: string): string {
  return `${nutzerId}/${id}-${sichererName(dateiname)}`;
}

export function titel(wunsch: string | null, dateiname: string): string {
  const t = (wunsch ?? '').trim() || dateiname.trim() || 'Unbenannte Quelle';
  return t.slice(0, 300);
}

export const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/;

export async function sha256(bytes: Uint8Array): Promise<string> {
  const hash = new Uint8Array(await crypto.subtle.digest('SHA-256', bytes as BufferSource));
  return Array.from(hash, (b) => b.toString(16).padStart(2, '0')).join('');
}
