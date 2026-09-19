import type { APIRoute } from "astro";
import {
  jsonResponse,
  parseOfferingParam,
  requireAuthenticatedViewer,
  requireSameOriginRequest,
} from "../../../../lib/http/endpoint";
import { routes } from "../../../../lib/routes";

export const prerender = false;

export const POST: APIRoute = async (context) => {
  const { params, redirect, request } = context;
  const originError = requireSameOriginRequest(request);
  if (originError) return originError;

  const offeringKey = parseOfferingParam(params);
  if (!offeringKey) return jsonResponse({ error: "course_not_found" }, 404);

  const referer = request.headers.get("Referer");
  let destination: URL;
  try {
    destination = referer
      ? new URL(referer)
      : new URL(routes.course.path({ offeringKey }), request.url);
  } catch {
    return jsonResponse({ error: "invalid_course_destination" }, 403);
  }
  if (destination.origin !== new URL(request.url).origin) {
    return jsonResponse({ error: "invalid_course_destination" }, 403);
  }

  const authenticated = await requireAuthenticatedViewer(context);
  if (authenticated instanceof Response) return authenticated;

  const { error } = await authenticated.supabase.rpc("request_course_access", {
    p_offering_key: offeringKey,
  });
  if (error) {
    return jsonResponse({ error: "course_access_unavailable" }, 503);
  }

  return redirect(destination.pathname + destination.search, 303);
};
