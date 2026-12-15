import { defineConfig } from "astro/config";

export default defineConfig({
  output: "static",
  build: { inlineStylesheets: "never" },
  server: { host: "127.0.0.1", port: 55410 },
  vite: {
    server: {
      strictPort: true,
      cors: false,
      // Keep the browser on the operator origin, including cookies and CSRF.
      proxy: { "/v1/": { target: "http://127.0.0.1:55411", proxyTimeout: 18_000 } },
    },
  },
});
