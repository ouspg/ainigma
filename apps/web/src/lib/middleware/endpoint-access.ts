import { defineMiddleware } from "astro:middleware";
import { loadCourseMembership } from "../learning/course-access";
import { loadVerifiedUserId } from "../auth/viewer";
import { jsonResponse, mapRpcError, requestMediaType } from "../http/endpoint";
import { logOperationError } from "../observability/request-tracing";
import { getServerSupabaseClient } from "../supabase/server";
import { requestPipelineState } from "./request-state";

/** Enforce endpoint policies before any handler or endpoint-specific data work. */
export const enforceEndpointAccess = defineMiddleware(async (context, next) => {
  const state = requestPipelineState(context);
  const resolution = state.route;
  if (resolution.status !== "matched" || resolution.route.kind !== "endpoint") return next();
  const route = resolution.route;

  if (route.method === "POST") {
    if (context.request.headers.get("Origin") !== context.url.origin) {
      return jsonResponse({ error: "invalid_request_origin" }, 403);
    }
    const mediaType = requestMediaType(context.request);
    switch (route.bodyPolicy) {
      case "none":
        break;
      case "json":
        if (mediaType !== "application/json")
          return jsonResponse({ error: "json_content_type_required" }, 415);
        break;
      case "form":
        if (
          mediaType !== "application/x-www-form-urlencoded" &&
          mediaType !== "multipart/form-data"
        ) {
          return jsonResponse({ error: "form_content_type_required" }, 415);
        }
        break;
      case "formOrJson":
        if (mediaType !== "application/x-www-form-urlencoded" && mediaType !== "application/json") {
          return jsonResponse({ error: "form_or_json_required" }, 415);
        }
        break;
    }
  }

  if (route.authPolicy === "public") {
    state.endpoint = route;
    return next();
  }
  const supabase = getServerSupabaseClient(context);
  let userId: string | null;
  try {
    userId = await loadVerifiedUserId(supabase);
  } catch (error) {
    logOperationError(context, "supabase.auth.verify.endpoint.error", error);
    return jsonResponse({ error: "authentication_unavailable" }, 503);
  }
  if (userId === null) return jsonResponse({ error: "sign_in_required" }, 401);
  if (route.authPolicy === "authenticated") {
    state.endpoint = { ...route, supabase, userId };
    return next();
  }
  try {
    const membership = await loadCourseMembership(supabase, route.params.courseRouteKey);
    if (!membership) return jsonResponse({ error: "course_access_required" }, 403);
    state.endpoint = { ...route, supabase, userId, membership };
  } catch (error) {
    return mapRpcError(error, context, "course_access_unavailable");
  }
  return next();
});
