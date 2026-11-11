import { fileURLToPath } from "node:url";
import { unified } from "@astrojs/markdown-remark";
import nimbus, { defineConfig as defineNimbusConfig } from "@cloudflare/nimbus-docs";
import tailwindcss from "@tailwindcss/vite";
import { defineConfig } from "astro/config";
import { docsSites } from "./config/sites.mjs";
import { docsVersions } from "./config/versions.mjs";
import { remarkDocsLinks } from "./src/lib/remark-docs-links.mjs";

const repositoryUrl = "https://github.com/ouspg/ainigma";
const astroIconComponents = fileURLToPath(
  new URL("./src/components/astro-icon-components.ts", import.meta.url),
);
const site = process.env.DOCS_SITE?.trim() || "http://localhost:4324";
const encodedGitRef = docsVersions.gitRef.split("/").map(encodeURIComponent).join("/");

const nimbusConfig = defineNimbusConfig({
  site,
  title: "Ainigma Docs",
  description: "Architecture, development, and operations documentation for Ainigma.",
  locale: "en",
  homeLabel: "Ainigma",
  github: repositoryUrl,
  editPattern: `${repositoryUrl}/edit/${encodedGitRef}/{path}`,
  socialImageAlt: "Ainigma documentation",
  agents: {
    // Origin-root discovery (/.well-known and homepage rel links) belongs to
    // the build mounted at the origin root. Release builds and builds under
    // DOCS_ROOT_PATH share that origin, so they must not publish their own.
    discovery: docsVersions.current.base === "/",
  },
  head: [
    {
      tag: "link",
      attrs: { rel: "icon", href: `${docsVersions.current.base}favicon.svg` },
    },
  ],
  sidebar: {
    // The content filesystem owns group membership; this config supplies
    // root landing links and labels while product tabs stay in sites.mjs.
    scope: "full",
    overviewLabel: "Overview",
    items: [
      { label: "Overview", link: "/" },
      { label: "Core philosophy", link: "/core-philosophy/" },
      {
        label: "Architecture",
        items: [{ autogenerate: { directory: "architecture" } }],
        landing: "/architecture/",
      },
      ...docsSites.map(({ slug, label }) => ({
        label,
        autogenerate: { directory: slug },
      })),
    ],
  },
});

export default defineConfig({
  base: docsVersions.current.base,
  output: "static",
  trailingSlash: "always",
  prefetch: {
    prefetchAll: true,
    defaultStrategy: "hover",
  },
  vite: {
    plugins: [tailwindcss()],
    resolve: {
      alias: {
        "astro-icon/components": astroIconComponents,
      },
    },
  },
  integrations: [
    nimbus(nimbusConfig, {
      // Nimbus admonitions need its native Sätteri processor. This site keeps
      // unified for remarkDocsLinks and authors no admonition directives.
      admonitions: false,
      markdown: {
        processor: unified({
          remarkPlugins: [
            [
              remarkDocsLinks,
              {
                base: docsVersions.current.base,
                docsRoot: new URL("./src/content/docs/", import.meta.url),
                repositoryRoot: new URL("../", import.meta.url),
                gitRef: docsVersions.gitRef,
                repositoryUrl,
              },
            ],
          ],
        }),
      },
      rules: {
        "nimbus/frontmatter-shape": "error",
        "nimbus/internal-link": "error",
      },
    }),
  ],
});
