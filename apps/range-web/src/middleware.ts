import { defineMiddleware } from "astro:middleware";

declare const __RANGE_DEV_API__: string;

// Rust serves built pages directly. During live editing Astro renders the
// same static page, so request only its policy, without browser headers.
export const onRequest = defineMiddleware(async (_, next) => {
  const page = await next();
  if (!import.meta.env.DEV || !page.headers.get("content-type")?.startsWith("text/html"))
    return page;
  const policy = await fetch(__RANGE_DEV_API__, {
    method: "HEAD",
    credentials: "omit",
    redirect: "error",
    signal: AbortSignal.timeout(2000),
  }).catch(() => undefined);
  const csp = policy?.headers.get("content-security-policy");
  const nonce = csp?.match(/script-src 'nonce-([A-Za-z0-9+/]{32})'/)?.[1];
  if (!policy?.ok || !nonce) {
    return new Response("The range API is unavailable.", {
      status: 503,
      headers: { "cache-control": "no-store", "content-security-policy": "default-src 'none'" },
    });
  }
  const headers = new Headers(page.headers);
  for (const [name, value] of policy.headers) {
    if (
      name.endsWith("-policy") ||
      ["cache-control", "x-content-type-options", "x-frame-options"].includes(name)
    )
      headers.set(name, value);
  }
  // Only Astro's module entries and Vite styles receive the nonce. The
  // Vite client reads the meta tag when it replaces styles during HMR.
  const html = (await page.text())
    .replace("<head>", `<head><meta property="csp-nonce" nonce="${nonce}">`)
    .replaceAll('<style data-vite-dev-id="', `<style nonce="${nonce}" data-vite-dev-id="`)
    .replace(/<script type="module" src="\/(?:@vite\/client|src\/[^"]+)"\s*>/g, (tag) =>
      tag.replace("<script ", `<script nonce="${nonce}" `),
    );
  return new Response(html, { status: page.status, headers });
});
