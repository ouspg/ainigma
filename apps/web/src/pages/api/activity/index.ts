import type { APIRoute } from "astro";
import { jsonResponse, requireEndpointRequest } from "../../../lib/http/endpoint";
import { loadParticipantActivity } from "../../../lib/learning/repository";
import { logOperationError } from "../../../lib/observability/log";

export const GET: APIRoute = async (context) => {
  const authenticated = requireEndpointRequest(context, "activityFeed");

  try {
    return jsonResponse({ activity: await loadParticipantActivity(authenticated.supabase) });
  } catch (error) {
    logOperationError(context, "supabase.rpc.list_my_activity.endpoint.error", error);
    return jsonResponse({ error: "activity_unavailable" }, 503);
  }
};
