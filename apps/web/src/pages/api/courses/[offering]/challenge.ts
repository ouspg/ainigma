import type { APIRoute, AstroCookies } from "astro";
import {
  findCourseMembership,
  listCourseMemberships,
  type CourseMembership,
} from "../../../../lib/auth/course-access";
import {
  AssignmentRpcError,
  loadAssignmentProgress,
  setAssignmentBookmark,
  submitAssignmentAnswer,
} from "../../../../lib/progress/assignment-progress";
import { getChallengeFeedback } from "../../../../lib/challenges/repository";
import { challengeSubmissionSchema } from "../../../../lib/challenges/submission";
import { markPrivateNoStore } from "../../../../lib/http/response-cache";
import {
  parseCourseOfferingKey,
  type CourseOfferingKey,
} from "../../../../lib/learning/identifiers";
import { createServerSupabaseClient } from "../../../../lib/supabase/server";

export const prerender = false;

interface AuthorizedChallengeRequest {
  offeringKey: CourseOfferingKey;
  membership: CourseMembership;
  supabase: ReturnType<typeof createServerSupabaseClient>;
}

function jsonResponse(body: object, status = 200): Response {
  return markPrivateNoStore(
    new Response(JSON.stringify(body), {
      status,
      headers: { "Content-Type": "application/json" },
    }),
  );
}

function assignmentErrorResponse(error: unknown): Response {
  if (error instanceof AssignmentRpcError) {
    const status =
      error.rpcCode === "PT400"
        ? 400
        : error.rpcCode === "PT401"
          ? 401
          : error.rpcCode === "PT403"
            ? 403
            : error.rpcCode === "PT404"
              ? 404
              : error.rpcCode === "PT409"
                ? 409
                : 503;
    return jsonResponse(
      { error: status === 503 ? "activity_unavailable" : error.rpcMessage },
      status,
    );
  }
  console.error("[ainigma assignment]", error);
  return jsonResponse({ error: "activity_unavailable" }, 503);
}

async function authorizeChallengeRequest(
  cookies: AstroCookies,
  params: Record<string, string | undefined>,
  request: Request,
): Promise<AuthorizedChallengeRequest | Response> {
  const offeringValue = params.offering;
  if (!offeringValue) return jsonResponse({ error: "course_not_found" }, 404);

  let offeringKey: CourseOfferingKey;
  try {
    offeringKey = parseCourseOfferingKey(offeringValue);
  } catch {
    return jsonResponse({ error: "course_not_found" }, 404);
  }

  const supabase = createServerSupabaseClient({ request, cookies });
  const { data: claims, error: claimsError } = await supabase.auth.getClaims();
  if (claimsError || !claims?.claims?.sub) {
    return jsonResponse({ error: "sign_in_required" }, 401);
  }

  let memberships;
  try {
    memberships = await listCourseMemberships(supabase);
  } catch (error) {
    return assignmentErrorResponse(error);
  }
  const membership = findCourseMembership(memberships, offeringKey);
  if (!membership) return jsonResponse({ error: "course_access_required" }, 403);

  return { offeringKey, membership, supabase };
}

export const GET: APIRoute = async ({ cookies, params, request }) => {
  const authorized = await authorizeChallengeRequest(cookies, params, request);
  if (authorized instanceof Response) return authorized;

  const taskId = new URL(request.url).searchParams.get("taskId");
  if (!taskId) return jsonResponse({ error: "invalid_challenge_request" }, 400);

  try {
    const progress = await loadAssignmentProgress(
      authorized.supabase,
      authorized.offeringKey,
      taskId,
    );
    return jsonResponse({ progress });
  } catch (error) {
    return assignmentErrorResponse(error);
  }
};

export const POST: APIRoute = async ({ cookies, params, request }) => {
  if (request.headers.get("Origin") !== new URL(request.url).origin) {
    return jsonResponse({ error: "invalid_course_request" }, 403);
  }

  const authorized = await authorizeChallengeRequest(cookies, params, request);
  if (authorized instanceof Response) return authorized;

  let payload: unknown;
  try {
    payload = await request.json();
  } catch {
    return jsonResponse({ error: "invalid_challenge_request" }, 400);
  }
  const submission = challengeSubmissionSchema.safeParse(payload);
  if (!submission.success) {
    return jsonResponse({ error: "invalid_challenge_request" }, 400);
  }

  const stepId = submission.data.type === "flag" ? null : submission.data.stepId;
  const feedback = getChallengeFeedback(
    authorized.membership.courseDefinitionKey,
    submission.data.taskId,
    stepId,
  );
  if ("error" in feedback) return jsonResponse({ error: feedback.error }, 404);

  try {
    const progress = await loadAssignmentProgress(
      authorized.supabase,
      authorized.offeringKey,
      submission.data.taskId,
    );

    let isCorrect: boolean;
    if (submission.data.type === "bookmark") {
      const bookmark = await setAssignmentBookmark(authorized.supabase, {
        offeringKey: authorized.offeringKey,
        assignmentKey: submission.data.taskId,
        assignmentVersion: progress.assignmentVersion,
        subpartKey: submission.data.stepId,
        completed: true,
      });
      isCorrect = bookmark.completed;
    } else {
      const answer = await submitAssignmentAnswer(authorized.supabase, {
        assignmentId: progress.assignmentId,
        answer: submission.data.value,
        idempotencyKey: submission.data.idempotencyKey,
        subpartKey: submission.data.type === "flag" ? null : submission.data.stepId,
      });
      isCorrect = answer.verdict === "correct";
    }

    const nextProgress = await loadAssignmentProgress(
      authorized.supabase,
      authorized.offeringKey,
      submission.data.taskId,
    );
    return jsonResponse({
      isCorrect,
      message: isCorrect ? feedback.successMessage : feedback.errorMessage,
      progress: nextProgress,
    });
  } catch (error) {
    return assignmentErrorResponse(error);
  }
};
