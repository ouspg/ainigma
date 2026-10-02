import type { APIRoute } from "astro";
import {
  jsonResponse,
  requireEndpointRequest,
  mapRpcError,
  sameOriginFormDestination,
} from "../../../../lib/http/endpoint";
import { routes } from "../../../../lib/routes";

export const prerender = false;

export const POST: APIRoute = async (context) => {
  const { redirect, request } = context;
  const authenticated = requireEndpointRequest(context, "courseAccessRequest");
  const { courseRouteKey } = authenticated.params;

  const destination = sameOriginFormDestination(request, routes.course.path({ courseRouteKey }));
  if (!destination) return jsonResponse({ error: "invalid_course_destination" }, 403);

  const { error } = await authenticated.supabase.rpc("request_course_access", {
    p_course_route_key: courseRouteKey,
  });
  if (error) {
    return error.code === "PT404"
      ? jsonResponse({ error: "course_not_found" }, 404)
      : mapRpcError(error, context, "course_access_unavailable");
  }

  return redirect(destination, 303);
};
