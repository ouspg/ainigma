import type { APIRoute } from "astro";
import { jsonResponse, requireEndpointRequest } from "../../../lib/http/endpoint";
import { loadLearnerActivity } from "../../../lib/learning/repository";
import { logOperationError } from "../../../lib/observability/request-tracing";

export const prerender = false;

export const GET: APIRoute = async (context) => {
  const authenticated = requireEndpointRequest(context, "activityFeed");

  try {
    return jsonResponse({ activity: await loadLearnerActivity(authenticated.supabase) });
  } catch (error) {
    logOperationError(context, "supabase.rpc.list_my_activity.endpoint.error", error);
    return jsonResponse({ error: "activity_unavailable" }, 503);
  }
};
