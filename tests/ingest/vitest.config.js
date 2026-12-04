import { defineConfig } from 'vitest/config';

export default defineConfig({
  test: {
    // Nacheinander: beide Dateien arbeiten auf derselben Queue
    fileParallelism: false,
    testTimeout: 60_000,
    hookTimeout: 60_000,
  },
});
