/**
 * The app's cookie policy. One build-time decision governs every cookie:
 * production is served over https, the development server is http.
 *
 * `import.meta.env.PROD` is replaced by the bundler, so each bundle contains
 * exactly one policy — the `Secure` flag and the `__Host-` identity are never
 * decided at runtime.
 *
 * A secure build uses the strictest form available: `__Host-` names, which the
 * browser grants only to cookies that are `Secure`, use `Path=/` and carry no
 * `Domain`, together with `SameSite=Strict`. The http development server cannot
 * use `Secure` at all (Safari rejects such cookies), so development keeps the
 * same attributes under the plain name.
 */
export const COOKIE_SECURE = import.meta.env.PROD;

/** The `Path` every app cookie is written with. */
export const COOKIE_PATH = "/";

/** Cross-site requests never carry these cookies. */
export const COOKIE_SAME_SITE = "Strict";

/** The name a cookie is written and read under in this build. */
export function cookieName(baseName: string): string {
  return `${COOKIE_SECURE ? "__Host-" : ""}${baseName}`;
}

/** The full attribute list, so no cookie can be written with a weaker subset. */
export function cookieAttributes(maxAgeSeconds: number): string {
  const attributes = [
    `Path=${COOKIE_PATH}`,
    `Max-Age=${maxAgeSeconds}`,
    `SameSite=${COOKIE_SAME_SITE}`,
  ];
  if (COOKIE_SECURE) {
    attributes.push("Secure");
  }
  return attributes.join("; ");
}

export type CookieSource = {
  get(name: string): { readonly value: string } | undefined;
};

/**
 * Reads a cookie written under this policy. Only the accepted name is
 * considered: in a secure build that is the `__Host-` name, and the browser
 * grants that prefix only to cookies that are `Secure`, scoped to `Path=/` and
 * free of `Domain`. A cookie under any other name is ignored, because nothing
 * about it carries those guarantees.
 */
export function readCookie(source: CookieSource, baseName: string): string | undefined {
  return source.get(cookieName(baseName))?.value;
}
