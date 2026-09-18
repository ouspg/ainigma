import type { APIRoute } from "astro";
import { jsonResponse, requireSameOriginJson } from "../../lib/http/endpoint";
import { createServerSupabaseClient } from "../../lib/supabase/server";

export const prerender = false;

export const POST: APIRoute = async (context) => {
  const originError = requireSameOriginJson(context.request);
  if (originError) return originError;

  // Local sign-out is intentionally idempotent: Supabase also clears stale
  // auth cookies when there is no valid server session to authenticate first.
  const supabase = createServerSupabaseClient(context);
  const { error } = await supabase.auth.signOut({ scope: "local" });
  return error
    ? jsonResponse({ error: "sign_out_unavailable" }, 503)
    : jsonResponse({ signedOut: true });
};
