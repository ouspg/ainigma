import type { APIRoute } from "astro";
import { jsonResponse, requireAuthenticatedViewer } from "../../../lib/http/endpoint";
import { loadLearnerActivity } from "../../../lib/learning/repository";

export const prerender = false;

export const GET: APIRoute = async (context) => {
  const authenticated = await requireAuthenticatedViewer(context);
  if (authenticated instanceof Response) return authenticated;

  try {
    return jsonResponse({ activity: await loadLearnerActivity(authenticated.supabase) });
  } catch (error) {
    console.error("[ainigma activity]", {
      event: "supabase.rpc.list_my_activity.endpoint.error",
      trace_id: context.locals.traceId,
      error,
    });
    return jsonResponse({ error: "activity_unavailable" }, 503);
  }
};
