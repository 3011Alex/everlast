import path from 'node:path';

/** @type {import('next').NextConfig} */
const config = {
  // Eigenständiger Server für das Container-Image; im pnpm-Monorepo ab dem Repo-Root tracen
  output: 'standalone',
  outputFileTracingRoot: path.join(import.meta.dirname, '../..'),
  poweredByHeader: false,
  // Keine Kompression in Next: sie puffert Antworten und hielte die Chat-Ereignisse (SSE) zurück
  compress: false,
};

export default config;
