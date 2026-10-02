import type { APIRoute } from "astro";
import { safeInternalPath } from "../../lib/auth/redirects";
import { jsonResponse, requestMediaType } from "../../lib/http/endpoint";
import { readBoundedForm } from "../../lib/http/request-body";
import { logOperationError } from "../../lib/observability/request-tracing";
import { routes } from "../../lib/routes";
import { getServerSupabaseClient } from "../../lib/supabase/server";

export const prerender = false;

export const POST: APIRoute = async (context) => {
  const { request } = context;
  const isJson = requestMediaType(request) === "application/json";

  let returnTo = routes.home.path();
  if (!isJson) {
    const body = await readBoundedForm(request);
    if ("response" in body) return body.response;
    const submittedReturnTo = body.data.get("returnTo");
    returnTo = safeInternalPath(
      typeof submittedReturnTo === "string" ? submittedReturnTo : null,
      routes.home.path(),
    );
  }

  // Local sign-out is intentionally idempotent: Supabase also clears stale
  // auth cookies when there is no valid server session to authenticate first.
  const supabase = getServerSupabaseClient(context);
  const { error } = await supabase.auth.signOut({ scope: "local" });
  if (error) {
    logOperationError(context, "supabase.auth.sign_out.error", error);
    return jsonResponse({ error: "sign_out_unavailable" }, 503);
  }
  return isJson ? jsonResponse({ signedOut: true }) : context.redirect(returnTo, 303);
};
