import { createServerClient, parseCookieHeader } from "@supabase/ssr";
import type { APIContext } from "astro";
import { requestPipelineState } from "../middleware/request-state";
import { getSupabasePublicConfig } from "./config";
import type { Database } from "./database.types";
import { recordSupabaseResponseHeaders } from "./response-headers";

type ServerClientContext = Pick<APIContext, "cookies" | "locals" | "request">;

export function createServerSupabaseClient(context: ServerClientContext) {
  const { cookies, request } = context;
  const pendingHeaders = requestPipelineState(context).supabaseResponseHeaders;
  const { url, publishableKey } = getSupabasePublicConfig();

  return createServerClient<Database>(url, publishableKey, {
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
