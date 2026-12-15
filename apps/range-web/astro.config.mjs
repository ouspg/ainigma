import { defineConfig } from "astro/config";

const api = "http://127.0.0.1:55400";

export default defineConfig({
  output: "static",
  build: { inlineStylesheets: "never" },
  devToolbar: { enabled: false },
  server: { host: "127.0.0.1", port: 55410 },
  vite: {
    define: { __RANGE_DEV_API__: JSON.stringify(api) },
    server: {
      strictPort: true,
      cors: false,
      // Keep the browser on the operator origin, including cookies and CSRF.
      proxy: { "/v1/": { target: api, proxyTimeout: 18_000 } },
    },
  },
});
