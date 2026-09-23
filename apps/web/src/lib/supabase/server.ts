import { createServerClient, parseCookieHeader } from "@supabase/ssr";
import type { APIContext } from "astro";
import { withFetchTimeout } from "../http/fetch-timeout";
import { requestPipelineState } from "../middleware/request-state";
import { getSupabaseServerConfig } from "./config";
import type { Database } from "@ainigma/supabase-types/public";
import { recordSupabaseResponseHeaders } from "./response-headers";

type ServerClientContext = Pick<APIContext, "cookies" | "locals" | "request">;
const fetchSupabase = withFetchTimeout(globalThis.fetch, 10_000);

export function createServerSupabaseClient(context: ServerClientContext) {
  const { cookies, request } = context;
  const pendingHeaders = requestPipelineState(context).supabaseResponseHeaders;
  const { url, publishableKey } = getSupabaseServerConfig();

  return createServerClient<Database>(url, publishableKey, {
    global: { fetch: fetchSupabase },
    cookies: {
      getAll() {
        return parseCookieHeader(request.headers.get("Cookie") ?? "");
      },
      setAll(cookiesToSet, headers) {
        cookiesToSet.forEach(({ name, value, options }) => cookies.set(name, value, options));
        recordSupabaseResponseHeaders(pendingHeaders, headers);
      },
    },
  });
}
