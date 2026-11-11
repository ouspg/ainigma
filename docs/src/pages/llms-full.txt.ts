// Full-corpus markdown for AI agents — every published page in one document.
// Nimbus prepares it at build time with the versioned Astro base applied.
import { llmsFullRoute } from "@cloudflare/nimbus-docs/agent-endpoints";

export const prerender = true;
export const { GET } = llmsFullRoute();
