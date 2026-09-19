// @ts-check
import { fileURLToPath } from "node:url";
import { defineConfig } from "astro/config";
import mdx from "@astrojs/mdx";
import { satteri } from "@astrojs/markdown-satteri";
import node from "@astrojs/node";
import react from "@astrojs/react";
import asm from "shiki/langs/asm.mjs";
import c from "shiki/langs/c.mjs";
import ini from "shiki/langs/ini.mjs";
import javascript from "shiki/langs/javascript.mjs";
import json from "shiki/langs/json.mjs";
import mermaid from "shiki/langs/mermaid.mjs";
import python from "shiki/langs/python.mjs";
import shellscript from "shiki/langs/shellscript.mjs";
import shellsession from "shiki/langs/shellsession.mjs";
import sql from "shiki/langs/sql.mjs";
import { loadEnv } from "vite";
import { resolveFeatureFlags } from "./src/lib/features.ts";
import { satteriActivityOutline } from "./src/lib/markdown/satteri-activity-outline.ts";

const appRoot = fileURLToPath(new URL(".", import.meta.url));
const mode =
  process.env.NODE_ENV === "production" ? "production" : "development";
// Keep syntax grammars explicit. Shiki runs at build/server-render time, so
// these do not become client-side code, but the list still documents and
// preloads the languages we intentionally support.
const shikiLanguages = [
  asm,
  c,
  ini,
  javascript,
  json,
  mermaid,
  python,
  shellscript,
  shellsession,
  sql,
].flat();
const shikiLanguageAliases = {
  bash: "shellscript",
  console: "shellsession",
  sh: "shellscript",
  shell: "shellscript",
};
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
        .some(
          (token) => token === "line-numbers" || token === "line-numbers=true",
        );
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
          entrypoint: fileURLToPath(
            new URL("./src/dev/dev-local-auth-route.ts", import.meta.url),
          ),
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
    // Astro does not cover JSON requests; those are checked by the endpoint guard.
    checkOrigin: true,
  },
  vite: {
    resolve: {
      alias: {
        "@course-components": fileURLToPath(
          new URL("./src/components/content", import.meta.url),
        ),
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
      langs: shikiLanguages,
      langAlias: shikiLanguageAliases,
      themes: {
        "academic-light": "github-light",
        "academic-dark": "github-dark",
        "terminal-light": "vitesse-light",
        "terminal-dark": "vitesse-dark",
      },
      defaultColor: false,
      transformers: [shikiLineNumbersTransformer],
    },
  },
  integrations: [react(), mdx(), localAuthDevRoute()],
});
