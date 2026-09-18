import type { APIRoute } from "astro";
import { safeInternalPath } from "../../lib/auth/redirects";
import {
  jsonResponse,
  requireSameOriginJson,
  requireSameOriginRequest,
} from "../../lib/http/endpoint";
import { routes } from "../../lib/routes";
import { createServerSupabaseClient } from "../../lib/supabase/server";

export const prerender = false;

export const POST: APIRoute = async (context) => {
  const { request } = context;
  const mediaType = request.headers.get("Content-Type")?.split(";", 1)[0]?.trim().toLowerCase();
  const isJson = mediaType === "application/json";
  const isForm = mediaType === "application/x-www-form-urlencoded";
  const originError = isJson ? requireSameOriginJson(request) : requireSameOriginRequest(request);
  if (originError) return originError;
  if (!isJson && !isForm) return jsonResponse({ error: "form_or_json_required" }, 415);

  let returnTo = routes.home.path();
  if (isForm) {
    const formData = await request.formData();
    const submittedReturnTo = formData.get("returnTo");
    returnTo = safeInternalPath(
      typeof submittedReturnTo === "string" ? submittedReturnTo : null,
      routes.home.path(),
    );
  }

  // Local sign-out is intentionally idempotent: Supabase also clears stale
  // auth cookies when there is no valid server session to authenticate first.
  const supabase = createServerSupabaseClient(context);
  const { error } = await supabase.auth.signOut({ scope: "local" });
  if (error) return jsonResponse({ error: "sign_out_unavailable" }, 503);
  return isJson ? jsonResponse({ signedOut: true }) : context.redirect(returnTo, 303);
};
