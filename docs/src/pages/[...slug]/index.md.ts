// Per-page `/<slug>/index.md` — the clean-markdown alternate of every indexed
// page. Nimbus prepares each document at build time with the versioned Astro
// base applied.
import { markdownRoute } from "@cloudflare/nimbus-docs/agent-endpoints";

export const prerender = true;
export const { GET, getStaticPaths } = markdownRoute();
