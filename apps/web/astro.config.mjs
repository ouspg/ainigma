// @ts-check
import { fileURLToPath } from "node:url";
import { defineConfig } from "astro/config";
import mdx from "@astrojs/mdx";
import { satteri } from "@astrojs/markdown-satteri";
import node from "@astrojs/node";
import react from "@astrojs/react";
import { loadEnv } from "vite";
import { resolveFeatureFlags } from "./src/lib/features.ts";
import { satteriActivityOutline } from "./src/lib/markdown/satteri-activity-outline.ts";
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
const featureFlags = resolveFeatureFlags({
  ...loadEnv(mode, appRoot, ""),
  ...process.env,
});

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
          prerender: false,
        });
      },
    },
  };
}

export default defineConfig({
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
    allowedDomains: [
      { hostname: "ainigma.ouspg.org", protocol: "https" },
      { hostname: "staging.ainigma.ouspg.org", protocol: "https" },
    ],
  },
  vite: {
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
    processor: satteri({ mdastPlugins: [satteriActivityOutline] }),
    shikiConfig: {
      langs: shikiGrammars,
      langAlias: shikiLanguageAliases,
      themes: shikiThemes,
      defaultColor: false,
      transformers: [shikiLineNumbersTransformer],
    },
  },
  integrations: [react(), mdx(), localAuthDevRoute()],
});
