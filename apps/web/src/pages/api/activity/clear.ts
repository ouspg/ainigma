import type { APIRoute } from "astro";
import {
  jsonResponse,
  requireAuthenticatedViewer,
  requireSameOriginJson,
} from "../../../lib/http/endpoint";
import { readBoundedJson } from "../../../lib/http/request-body";
import { clearLearnerActivity } from "../../../lib/learning/repository";

export const prerender = false;

function clearThroughEventId(value: unknown): number | null {
  if (!value || typeof value !== "object" || Array.isArray(value)) return null;
  const record = value as Record<string, unknown>;
  return Object.keys(record).length === 1 &&
    typeof record.eventId === "number" &&
    Number.isSafeInteger(record.eventId) &&
    record.eventId > 0
    ? record.eventId
    : null;
}

export const POST: APIRoute = async (context) => {
  const originError = requireSameOriginJson(context.request);
  if (originError) return originError;

  const body = await readBoundedJson(context.request, 256);
  if ("response" in body) return body.response;
  const eventId = clearThroughEventId(body.data);
  if (eventId === null) return jsonResponse({ error: "invalid_activity_cursor" }, 400);

  const authenticated = await requireAuthenticatedViewer(context);
  if (authenticated instanceof Response) return authenticated;

  try {
    const clearedThroughEventId = await clearLearnerActivity(authenticated.supabase, eventId);
    return jsonResponse({ clearedThroughEventId });
  } catch (error) {
    console.error("[ainigma activity]", {
      event: "supabase.rpc.clear_my_activity.endpoint.error",
      trace_id: context.locals.traceId,
      error,
    });
    return jsonResponse({ error: "activity_unavailable" }, 503);
  }
};
