import path from 'node:path';

/** @type {import('next').NextConfig} */
const config = {
  // Eigenständiger Server für das Container-Image; im pnpm-Monorepo ab dem Repo-Root tracen
  output: 'standalone',
  outputFileTracingRoot: path.join(import.meta.dirname, '../..'),
  poweredByHeader: false,
};

export default config;
