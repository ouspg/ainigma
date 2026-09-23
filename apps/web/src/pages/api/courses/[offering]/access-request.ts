import type { APIRoute } from "astro";
import {
  jsonResponse,
  parseCourseRouteParam,
  requireAuthenticatedViewer,
  requireSameOriginRequest,
  sameOriginFormDestination,
} from "../../../../lib/http/endpoint";
import { routes } from "../../../../lib/routes";
import { listAvailableCourseOfferings } from "../../../../lib/auth/course-access";
import { findOfferingForRouteKey } from "../../../../lib/learning/identifiers";

export const prerender = false;

export const POST: APIRoute = async (context) => {
  const { params, redirect, request } = context;
  const originError = requireSameOriginRequest(request);
  if (originError) return originError;

  const courseRouteKey = parseCourseRouteParam(params);
  if (!courseRouteKey) return jsonResponse({ error: "course_not_found" }, 404);

  const destination = sameOriginFormDestination(request, routes.course.path({ courseRouteKey }));
  if (!destination) return jsonResponse({ error: "invalid_course_destination" }, 403);

  const authenticated = await requireAuthenticatedViewer(context);
  if (authenticated instanceof Response) return authenticated;

  let offeringKey;
  try {
    const offerings = await listAvailableCourseOfferings(authenticated.supabase);
    offeringKey = findOfferingForRouteKey(offerings, courseRouteKey)?.offeringKey;
  } catch {
    return jsonResponse({ error: "course_access_unavailable" }, 503);
  }
  if (!offeringKey) return jsonResponse({ error: "course_not_found" }, 404);

  const { error } = await authenticated.supabase.rpc("request_course_access", {
    p_offering_key: offeringKey,
  });
  if (error) {
    return jsonResponse({ error: "course_access_unavailable" }, 503);
  }

  return redirect(destination, 303);
};
