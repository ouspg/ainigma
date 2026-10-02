import type { APIRoute } from "astro";
import { jsonResponse, requireEndpointRequest } from "../../../lib/http/endpoint";
import { readBoundedJson } from "../../../lib/http/request-body";
import { getSupabasePublicConfig } from "../../../lib/supabase/config";
import { logOperationError } from "../../../lib/observability/request-tracing";

export const prerender = false;

export const POST: APIRoute = async (context) => {
  const body = await readBoundedJson(context.request, 64);
  if ("response" in body) return body.response;
  if (
    !body.data ||
    typeof body.data !== "object" ||
    Array.isArray(body.data) ||
    Object.keys(body.data).length !== 0
  ) {
    return jsonResponse({ error: "invalid_realtime_session_request" }, 400);
  }

  const authenticated = requireEndpointRequest(context, "activityRealtimeSession");

  const { data, error } = await authenticated.supabase.auth.getSession();
  const session = data.session;
  if (error) {
    logOperationError(context, "supabase.auth.activity_realtime_session.error", error);
    return jsonResponse({ error: "authentication_unavailable" }, 503);
  }
  if (!session) return jsonResponse({ error: "sign_in_required" }, 401);

  // Middleware verified this same request-scoped client's
  // current token before it is returned for the private Realtime channel.
  const { publishableKey, url } = getSupabasePublicConfig();
  return jsonResponse({
    accessToken: session.access_token,
    expiresAt: session.expires_at ?? 0,
    publishableKey,
    realtimeUrl: new URL("/realtime/v1", url).href,
    topic: `user:${authenticated.userId}`,
  });
};
