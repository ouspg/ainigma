import type { APIContext } from "astro";
import { listCourseMemberships, type CourseMembership } from "../auth/course-access";
import {
  findOfferingForRouteKey,
  isCourseRouteKey,
  type CourseRouteKey,
} from "../learning/identifiers";
import { AssignmentRpcError } from "../progress/assignment-progress";
import type { AppPath } from "../routes";
import { createServerSupabaseClient } from "../supabase/server";
import { loadVerifiedUserId } from "../auth/viewer";

type EndpointContext = Pick<APIContext, "cookies" | "locals" | "params" | "request">;
type ServerSupabaseClient = ReturnType<typeof createServerSupabaseClient>;

export interface AuthenticatedEndpointRequest {
  readonly supabase: ServerSupabaseClient;
  readonly userId: string;
}

export interface CourseMemberEndpointRequest extends AuthenticatedEndpointRequest {
  readonly membership: CourseMembership;
}

export function jsonResponse(body: Readonly<Record<string, unknown>>, status = 200): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { "Content-Type": "application/json; charset=utf-8" },
  });
}

function sameOriginError(request: Request): Response | null {
  return request.headers.get("Origin") === new URL(request.url).origin
    ? null
    : jsonResponse({ error: "invalid_request_origin" }, 403);
}

/** Defense in depth for state-changing form endpoints covered by Astro's origin check. */
export function requireSameOriginRequest(request: Request): Response | null {
  return sameOriginError(request);
}

/** Astro does not apply its built-in origin check to application/json requests. */
export function requireSameOriginJson(request: Request): Response | null {
  const originError = sameOriginError(request);
  if (originError) return originError;

  const mediaType = request.headers.get("Content-Type")?.split(";", 1)[0]?.trim().toLowerCase();
  return mediaType === "application/json"
    ? null
    : jsonResponse({ error: "json_content_type_required" }, 415);
}

/** Return a same-origin form destination without permitting an open redirect. */
export function sameOriginFormDestination(request: Request, fallback: AppPath): string | null {
  const referer = request.headers.get("Referer");
  try {
    const destination = referer ? new URL(referer) : new URL(fallback, request.url);
    return destination.origin === new URL(request.url).origin
      ? destination.pathname + destination.search
      : null;
  } catch {
    return null;
  }
}

export function parseCourseRouteParam(params: APIContext["params"]): CourseRouteKey | null {
  const value = params.offering;
  return value && isCourseRouteKey(value) ? value : null;
}

export async function requireAuthenticatedViewer(
  context: EndpointContext,
): Promise<AuthenticatedEndpointRequest | Response> {
  const supabase = createServerSupabaseClient(context);
  try {
    const userId = await loadVerifiedUserId(supabase);
    return userId === null
      ? jsonResponse({ error: "sign_in_required" }, 401)
      : { supabase, userId };
  } catch (error) {
    console.error("[ainigma supabase]", {
      event: "supabase.auth.verify.endpoint.error",
      trace_id: context.locals.traceId,
      error,
    });
    return jsonResponse({ error: "authentication_unavailable" }, 503);
  }
}

export async function requireCourseMembership(
  context: EndpointContext,
  courseRouteKey: CourseRouteKey,
): Promise<CourseMemberEndpointRequest | Response> {
  const authenticated = await requireAuthenticatedViewer(context);
  if (authenticated instanceof Response) return authenticated;

  try {
    const memberships = await listCourseMemberships(authenticated.supabase);
    const membership = findOfferingForRouteKey(memberships, courseRouteKey);
    return membership
      ? { ...authenticated, membership }
      : jsonResponse({ error: "course_access_required" }, 403);
  } catch (error) {
    return mapAssignmentError(error);
  }
}

type AssignmentErrorStatus = 400 | 401 | 403 | 404 | 409 | 429 | 503;

function assignmentErrorStatus(code: string): AssignmentErrorStatus {
  switch (code) {
    case "PT400":
      return 400;
    case "PT401":
      return 401;
    case "PT403":
      return 403;
    case "PT404":
      return 404;
    case "PT409":
      return 409;
    case "PT429":
      return 429;
    default:
      return 503;
  }
}

export function mapAssignmentError(error: unknown): Response {
  if (error instanceof AssignmentRpcError) {
    const status = assignmentErrorStatus(error.rpcCode);
    if (status === 429) {
      console.warn("[ainigma assignment]", {
        event: "assignment.rate_limited",
        rpc_code: error.rpcCode,
        rpc_message: error.rpcMessage,
      });
    }
    return jsonResponse(
      { error: status === 503 ? "activity_unavailable" : error.rpcMessage },
      status,
    );
  }
  console.error("[ainigma assignment]", error);
  return jsonResponse({ error: "activity_unavailable" }, 503);
}
