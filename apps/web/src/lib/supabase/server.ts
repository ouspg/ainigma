import { createServerClient, parseCookieHeader, type CookieOptions } from "@supabase/ssr";
import type { APIContext } from "astro";
import { withFetchTimeout } from "../http/fetch-timeout";
import { requestPipelineState } from "../middleware/request-state";
import { getSupabaseServerConfig } from "./config";
import type { Database } from "@ainigma/supabase-types/public";
import { recordSupabaseResponseHeaders } from "./response-headers";

type ServerClientContext = Pick<APIContext, "cookies" | "locals" | "request">;
const fetchSupabase = withFetchTimeout(globalThis.fetch, 10_000);

/**
 * Auth cookies are only ever read on the server: the browser has no Supabase
 * client and receives its Realtime token from an authenticated endpoint, so the
 * session cookie can be httpOnly (the library default is not).
 *
 * `secure` follows the request protocol, which Astro derives from
 * `x-forwarded-proto` behind the edge proxy. Production HTTPS therefore gets
 * Secure cookies, while local HTTP development keeps working.
 *
 * SameSite stays Lax because the OAuth callback arrives as a cross-site
 * top-level navigation that has to carry the PKCE verifier cookie.
 */
export function authCookieOptions(request: Request): CookieOptions {
  return {
    httpOnly: true,
    secure: new URL(request.url).protocol === "https:",
    sameSite: "lax",
    path: "/",
  };
}

export function getServerSupabaseClient(context: ServerClientContext) {
  const state = requestPipelineState(context);
  if (state.supabase) return state.supabase;
  const { cookies, request } = context;
  const pendingHeaders = state.supabaseResponseHeaders;
  const { url, publishableKey } = getSupabaseServerConfig();

  return (state.supabase = createServerClient<Database>(url, publishableKey, {
    global: { fetch: fetchSupabase },
    cookieOptions: authCookieOptions(request),
    cookies: {
      getAll() {
        return parseCookieHeader(request.headers.get("Cookie") ?? "");
      },
      setAll(cookiesToSet, headers) {
        cookiesToSet.forEach(({ name, value, options }) => cookies.set(name, value, options));
        recordSupabaseResponseHeaders(pendingHeaders, headers);
      },
    },
  }));
}
