import type { APIRoute } from "astro";
import {
  loadAssignmentProgress,
  setAssignmentBookmark,
  submitAssignmentAnswer,
} from "../../../../lib/progress/assignment-progress";
import { getChallengeFeedback } from "../../../../lib/challenges/repository";
import { challengeSubmissionSchema } from "../../../../lib/challenges/submission";
import {
  jsonResponse,
  mapAssignmentError,
  parseOfferingParam,
  requireCourseMembership,
  requireSameOriginJson,
} from "../../../../lib/http/endpoint";

export const prerender = false;

export const GET: APIRoute = async (context) => {
  const { params, request } = context;
  const offeringKey = parseOfferingParam(params);
  if (!offeringKey) return jsonResponse({ error: "course_not_found" }, 404);

  const authorized = await requireCourseMembership(context, offeringKey);
  if (authorized instanceof Response) return authorized;

  const assignmentKey = new URL(request.url).searchParams.get("assignmentKey");
  if (!assignmentKey) return jsonResponse({ error: "invalid_challenge_request" }, 400);

  try {
    const progress = await loadAssignmentProgress(authorized.supabase, offeringKey, assignmentKey);
    return jsonResponse({ progress });
  } catch (error) {
    return mapAssignmentError(error);
  }
};

export const POST: APIRoute = async (context) => {
  const { params, request } = context;
  const originError = requireSameOriginJson(request);
  if (originError) return originError;

  const offeringKey = parseOfferingParam(params);
  if (!offeringKey) return jsonResponse({ error: "course_not_found" }, 404);

  const authorized = await requireCourseMembership(context, offeringKey);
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
    submission.data.assignmentKey,
    stepId,
  );
  if ("error" in feedback) return jsonResponse({ error: feedback.error }, 404);

  try {
    const progress = await loadAssignmentProgress(
      authorized.supabase,
      offeringKey,
      submission.data.assignmentKey,
    );

    let isCorrect: boolean;
    if (submission.data.type === "bookmark") {
      const bookmark = await setAssignmentBookmark(authorized.supabase, {
        offeringKey,
        assignmentKey: submission.data.assignmentKey,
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
      offeringKey,
      submission.data.assignmentKey,
    );
    return jsonResponse({
      isCorrect,
      message: isCorrect ? feedback.successMessage : feedback.errorMessage,
      progress: nextProgress,
    });
  } catch (error) {
    return mapAssignmentError(error);
  }
};
