import { defineConfig } from 'vite';

export default defineConfig({
  base: './', // the packed app is loaded from a file path, not a site root
  build: { target: 'es2022', outDir: 'dist', emptyOutDir: true },
  server: { host: true },
});
