import type { APIRoute } from "astro";
import {
  jsonResponse,
  requireAuthenticatedViewer,
  requireSameOriginJson,
} from "../../../lib/http/endpoint";
import { readBoundedJson } from "../../../lib/http/request-body";
import { getSupabasePublicConfig } from "../../../lib/supabase/config";

export const prerender = false;

export const POST: APIRoute = async (context) => {
  const originError = requireSameOriginJson(context.request);
  if (originError) return originError;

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

  const authenticated = await requireAuthenticatedViewer(context);
  if (authenticated instanceof Response) return authenticated;

  const { data, error } = await authenticated.supabase.auth.getSession();
  const session = data.session;
  if (error) {
    console.error("[ainigma activity]", {
      event: "supabase.auth.activity_realtime_session.error",
      trace_id: context.locals.traceId,
      error,
    });
    return jsonResponse({ error: "authentication_unavailable" }, 503);
  }
  if (!session) return jsonResponse({ error: "sign_in_required" }, 401);

  // requireAuthenticatedViewer verified this same request-scoped client's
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
