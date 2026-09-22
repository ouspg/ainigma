import type { APIRoute } from "astro";
import {
  loadAssignmentLabStatus,
  loadChallengeConnectionStatus,
  requestAssignmentLab,
  revealChallengeTicket,
  rotateChallengeTicket,
} from "../../../../lib/challenge-connection/repository";
import { challengeConnectionMutationSchema } from "../../../../lib/challenge-connection/contract";
import { assignmentKeySchema } from "../../../../lib/challenges/submission";
import {
  jsonResponse,
  mapAssignmentError,
  parseOfferingParam,
  requireCourseMembership,
  requireSameOriginJson,
} from "../../../../lib/http/endpoint";
import { readBoundedJson } from "../../../../lib/http/request-body";
import { markPrivateNoStore } from "../../../../lib/http/response-cache";
import { loadAssignmentProgress } from "../../../../lib/progress/assignment-progress";

export const prerender = false;

export const GET: APIRoute = async (context) => {
  const offeringKey = parseOfferingParam(context.params);
  if (!offeringKey) return jsonResponse({ error: "course_not_found" }, 404);
  const authorized = await requireCourseMembership(context, offeringKey);
  if (authorized instanceof Response) return authorized;
  const assignmentKey = assignmentKeySchema.safeParse(
    new URL(context.request.url).searchParams.get("assignmentKey"),
  );
  if (!assignmentKey.success) {
    return jsonResponse({ error: "invalid_challenge_request" }, 400);
  }

  try {
    const progress = await loadAssignmentProgress(
      authorized.supabase,
      offeringKey,
      assignmentKey.data,
    );
    const [lab, status] = await Promise.all([
      loadAssignmentLabStatus(authorized.supabase, progress.assignmentId),
      loadChallengeConnectionStatus(authorized.supabase, progress.assignmentId),
    ]);
    return markPrivateNoStore(jsonResponse({ lab, status }));
  } catch (error) {
    return mapAssignmentError(error);
  }
};

export const POST: APIRoute = async (context) => {
  const originError = requireSameOriginJson(context.request);
  if (originError) return originError;
  const offeringKey = parseOfferingParam(context.params);
  if (!offeringKey) return jsonResponse({ error: "course_not_found" }, 404);
  const authorized = await requireCourseMembership(context, offeringKey);
  if (authorized instanceof Response) return authorized;
  const body = await readBoundedJson(context.request, 1_024);
  if ("response" in body) return body.response;
  const mutation = challengeConnectionMutationSchema.safeParse(body.data);
  if (!mutation.success) {
    return jsonResponse({ error: "invalid_challenge_request" }, 400);
  }

  try {
    const progress = await loadAssignmentProgress(
      authorized.supabase,
      offeringKey,
      mutation.data.assignmentKey,
    );
    if (mutation.data.action === "start") {
      await requestAssignmentLab(
        authorized.supabase,
        progress.assignmentId,
        progress.assignmentVersion,
        mutation.data.idempotencyKey,
      );
      const [lab, status] = await Promise.all([
        loadAssignmentLabStatus(authorized.supabase, progress.assignmentId),
        loadChallengeConnectionStatus(authorized.supabase, progress.assignmentId),
      ]);
      return markPrivateNoStore(jsonResponse({ lab, status }));
    }

    // Ticket RPCs deliberately remain account-scoped and reusable. Loading
    // progress above binds this request to an assignment in the offering.
    const ticket =
      mutation.data.action === "reveal"
        ? await revealChallengeTicket(authorized.supabase)
        : await rotateChallengeTicket(authorized.supabase, mutation.data.expectedGeneration);
    return markPrivateNoStore(jsonResponse({ ticket }));
  } catch (error) {
    return mapAssignmentError(error);
  }
};
