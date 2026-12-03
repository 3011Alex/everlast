import { defineConfig } from 'vitest/config';

export default defineConfig({
  test: {
    // Alle Tests teilen sich eine Datenbank – nacheinander statt parallel
    fileParallelism: false,
    testTimeout: 20_000,
    hookTimeout: 30_000,
  },
});
