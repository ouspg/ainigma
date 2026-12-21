import { defineConfig } from "astro/config";
import executionPolicy from "../../cyber-range/client/src/execution-policy.json" with { type: "json" };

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
      // Astro can preload fonts before Vite has resolved the CSS imports.
      fs: { allow: [".", "../../node_modules/@fontsource/stix-two-text/files"] },
      // Keep the browser on the operator origin, including cookies and CSRF.
      proxy: {
        "/v1/": { target: api, proxyTimeout: executionPolicy.range_request_seconds * 1_000 },
      },
    },
  },
});
