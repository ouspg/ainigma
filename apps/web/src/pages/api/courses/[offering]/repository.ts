import type { APIRoute } from "astro";
import {
  jsonResponse,
  requireEndpointRequest,
  mapRpcError,
  sameOriginFormDestination,
} from "../../../../lib/http/endpoint";
import { requestMyCourseRepository } from "../../../../lib/learning/course-repository";
import { routes } from "../../../../lib/routes";

export const prerender = false;

export const POST: APIRoute = async (context) => {
  const { redirect, request } = context;
  const authenticated = requireEndpointRequest(context, "courseRepository");
  const { courseRouteKey } = authenticated.params;

  const destination = sameOriginFormDestination(request, routes.course.path({ courseRouteKey }));
  if (!destination) return jsonResponse({ error: "invalid_course_destination" }, 403);

  try {
    await requestMyCourseRepository(authenticated.supabase, courseRouteKey);
  } catch (error) {
    return mapRpcError(error, context, "course_repository_unavailable");
  }

  return redirect(destination, 303);
};
