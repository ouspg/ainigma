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

const appRoot = fileURLToPath(new URL(".", import.meta.url));
const mode = process.env.NODE_ENV === "production" ? "production" : "development";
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
    // Astro does not cover JSON requests; those are checked by the endpoint guard.
    checkOrigin: true,
  },
  vite: {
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
      themes: {
        light: "github-light",
        dark: "github-dark",
      },
      defaultColor: false,
    },
  },
  integrations: [react(), mdx(), localAuthDevRoute()],
});
