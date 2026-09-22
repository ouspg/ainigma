import type { APIRoute } from "astro";
import {
  jsonResponse,
  parseOfferingParam,
  requireAuthenticatedViewer,
  requireSameOriginRequest,
  sameOriginFormDestination,
} from "../../../../lib/http/endpoint";
import { requestMyCourseRepository } from "../../../../lib/learning/course-repository";
import { routes } from "../../../../lib/routes";
import { PublicRpcError } from "../../../../lib/supabase/rpc-error";

export const prerender = false;

export const POST: APIRoute = async (context) => {
  const { params, redirect, request } = context;
  const originError = requireSameOriginRequest(request);
  if (originError) return originError;

  const offeringKey = parseOfferingParam(params);
  if (!offeringKey) return jsonResponse({ error: "course_not_found" }, 404);

  const destination = sameOriginFormDestination(request, routes.course.path({ offeringKey }));
  if (!destination) return jsonResponse({ error: "invalid_course_destination" }, 403);

  const authenticated = await requireAuthenticatedViewer(context);
  if (authenticated instanceof Response) return authenticated;

  try {
    await requestMyCourseRepository(authenticated.supabase, offeringKey);
  } catch (error) {
    if (error instanceof PublicRpcError && error.rpcCode === "PT403") {
      return jsonResponse({ error: error.rpcMessage }, 403);
    }
    console.error("[ainigma repository]", {
      event: "course.repository.request.error",
      trace_id: context.locals.traceId,
      error,
    });
    return jsonResponse({ error: "course_repository_unavailable" }, 503);
  }

  return redirect(destination, 303);
};
