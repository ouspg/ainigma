// @ts-check
import { createHash } from "node:crypto";
import { readFileSync } from "node:fs";
import { fileURLToPath } from "node:url";
import { defineConfig, fontProviders } from "astro/config";
import { academicTypography } from "@ainigma/design-tokens/academic";
import mdx from "@astrojs/mdx";
import { satteri } from "@astrojs/markdown-satteri";
import node from "@astrojs/node";
import react from "@astrojs/react";
import { loadEnv } from "vite";
import { resolveFeatureFlags } from "./src/lib/features.ts";
import { shikiGrammars, shikiLanguageAliases, shikiThemes } from "./scripts/syntax-highlighting.ts";

const appRoot = fileURLToPath(new URL(".", import.meta.url));
const mode = process.env.NODE_ENV === "production" ? "production" : "development";
/** @type {import("shiki").ShikiTransformer} */
const shikiLineNumbersTransformer = {
  name: "ainigma-line-numbers",
  pre(node) {
    // Line numbers are opt-in with a fence such as: ```c line-numbers
    const rawMeta = this.options.meta?.__raw;
    const hasLineNumbers =
      typeof rawMeta === "string" &&
      rawMeta
        .split(/\s+/)
        .some((token) => token === "line-numbers" || token === "line-numbers=true");
    if (hasLineNumbers) node.properties.dataLineNumbers = "on";
  },
};
const environment = { ...loadEnv(mode, appRoot, ""), ...process.env };
const featureFlags = resolveFeatureFlags(environment);

// BaseLayout inlines this file verbatim before first paint; hashing the same file
// keeps its CSP allowance in step with every edit.
/** @type {`sha256-${string}`} */
const appearanceBootScriptHash = `sha256-${createHash("sha256")
  .update(readFileSync(new URL("./src/scripts/appearance-boot.js", import.meta.url)))
  .digest("base64")}`;

/**
 * The browser's only cross-origin connection is the Realtime socket to Supabase. Without a
 * configured URL the policy stays same-origin, so a missing value fails closed.
 * @param {string | undefined} supabaseUrl
 */
function supabaseConnectSources(supabaseUrl) {
  if (!supabaseUrl) return [];
  const http = new URL(supabaseUrl);
  const socket = new URL(http);
  socket.protocol = http.protocol === "https:" ? "wss:" : "ws:";
  return [http.origin, socket.origin];
}

const academicHeading = academicTypography.heading;
const plexSerif = (/** @type {string} */ file) => `./src/assets/fonts/ibm-plex-serif/${file}`;

/** @returns {import("astro").AstroIntegration} */
function localAuthDevRoute() {
  return {
    name: "ainigma-local-auth",
    hooks: {
      "astro:config:setup": ({ command, injectRoute }) => {
        if (command !== "dev") return;

        injectRoute({
          pattern: "/auth/local",
          entrypoint: fileURLToPath(new URL("./src/dev/dev-local-auth-route.ts", import.meta.url)),
        });
      },
    },
  };
}

export default defineConfig({
  // Pages render per request unless they opt in with `export const prerender = true`, so a
  // page that forgets the flag can never be frozen at build time as an anonymous visitor.
  output: "server",
  adapter: node({
    mode: "standalone",
  }),
  i18n: {
    defaultLocale: "en",
    locales: featureFlags.finnish ? ["en", "fi"] : ["en"],
    ...(featureFlags.finnish ? { fallback: { fi: "en" } } : {}),
    routing: {
      prefixDefaultLocale: false,
      fallbackType: "rewrite",
    },
  },
  security: {
    // Astro default; JSON requests are covered by the endpoint guard instead.
    checkOrigin: true,
    // Every allowance the pages need lives here. Astro adds a hash for each inline script it
    // emits to every page, which keeps ClientRouter navigation working. Styles allow inline
    // because Shiki and Astryx write style attributes. Production builds only: `astro dev`
    // sends no policy. Framing stays with the edge's X-Frame-Options, and form-action is
    // omitted because browsers check it on every OAuth redirect hop after /auth/start.
    csp: {
      scriptDirective: { resources: ["'self'"], hashes: [appearanceBootScriptHash] },
      styleDirective: { resources: ["'self'", "'unsafe-inline'"] },
      directives: [
        "default-src 'self'",
        `connect-src ${["'self'", ...supabaseConnectSources(environment.PUBLIC_SUPABASE_URL)].join(" ")}`,
        "object-src 'none'",
        "base-uri 'none'",
      ],
    },
    allowedDomains: [
      { hostname: "ainigma.ouspg.org", protocol: "https" },
      { hostname: "staging.ainigma.ouspg.org", protocol: "https" },
    ],
  },
  vite: {
    define: {
      "import.meta.env.AINIGMA_BUILD_FINNISH": featureFlags.finnish,
    },
    build: {
      rolldownOptions: {
        onLog(level, log, defaultHandler) {
          // Astro emits this marker for content asset propagation. Rolldown
          // cannot preserve custom directives in bundled modules, but Astro's
          // propagation data is carried by the generated module's export.
          if (
            level === "warn" &&
            log.code === "MODULE_LEVEL_DIRECTIVE" &&
            log.id?.includes("?astroPropagatedAssets") &&
            log.message.includes("use astro:head-inject")
          ) {
            return;
          }
          defaultHandler(level, log);
        },
      },
    },
    resolve: {
      alias: {
        "@course-components": fileURLToPath(new URL("./src/components/content", import.meta.url)),
      },
      // Keep React and ReactDOM as singletons in dev as well as production.
      // Source-package imports can otherwise produce a second module identity,
      // which makes otherwise valid hooks fail at runtime.
      dedupe: ["react", "react-dom"],
    },
  },
  markdown: {
    processor: satteri(),
    shikiConfig: {
      langs: shikiGrammars,
      langAlias: shikiLanguageAliases,
      themes: shikiThemes,
      defaultColor: false,
      transformers: [shikiLineNumbersTransformer],
    },
  },
  // The academic heading face, self-hosted. Astro serves it under a generated family name
  // with metric-matched fallbacks; the web theme reads it through the CSS variable.
  fonts: [
    {
      provider: fontProviders.local(),
      name: academicHeading.family,
      cssVariable: "--font-ibm-plex-serif",
      fallbacks: academicHeading.fallbacks
        .split(",")
        .map((font) => font.trim().replace(/^"(.*)"$/, "$1")),
      options: {
        variants: [
          { src: [plexSerif("ibm-plex-serif-regular.woff2")], weight: 400, style: "normal" },
          { src: [plexSerif("ibm-plex-serif-italic.woff2")], weight: 400, style: "italic" },
          { src: [plexSerif("ibm-plex-serif-semibold.woff2")], weight: 600, style: "normal" },
          { src: [plexSerif("ibm-plex-serif-bold.woff2")], weight: 700, style: "normal" },
        ],
      },
    },
  ],
  integrations: [react(), mdx(), localAuthDevRoute()],
});
