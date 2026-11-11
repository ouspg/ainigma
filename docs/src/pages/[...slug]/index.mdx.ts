// Per-page `/<slug>/index.mdx` — the authored source of every indexed page
// that has a body. Nimbus prepares each document at build time with the
// versioned Astro base applied.
import { markdownSourceRoute } from "@cloudflare/nimbus-docs/agent-endpoints";

export const prerender = true;
export const { GET, getStaticPaths } = markdownSourceRoute();
