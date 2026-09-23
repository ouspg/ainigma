import type { APIRoute } from "astro";
import {
  loadAssignmentDownloads,
  loadAssignmentWorkspaceStatus,
  loadChallengeConnectionStatus,
  requestAssignmentWorkspace,
  revealChallengeTicket,
  rotateChallengeTicket,
} from "../../../../lib/assignment-workspace/repository";
import { assignmentWorkspaceMutationSchema } from "../../../../lib/assignment-workspace/contract";
import { assignmentKeySchema } from "../../../../lib/challenges/submission";
import {
  jsonResponse,
  mapAssignmentError,
  parseCourseRouteParam,
  requireCourseMembership,
  requireSameOriginJson,
} from "../../../../lib/http/endpoint";
import { readBoundedJson } from "../../../../lib/http/request-body";
import { markPrivateNoStore } from "../../../../lib/http/response-cache";
import { loadAssignmentProgress } from "../../../../lib/progress/assignment-progress";
import { routes } from "../../../../lib/routes";
import type { CourseRouteKey } from "../../../../lib/learning/identifiers";

export const prerender = false;

type WorkspaceSupabaseClient = Parameters<typeof loadAssignmentWorkspaceStatus>[0];
type AssignmentProgress = Awaited<ReturnType<typeof loadAssignmentProgress>>;

async function loadWorkspaceResponse(
  supabase: WorkspaceSupabaseClient,
  courseRouteKey: CourseRouteKey,
  progress: AssignmentProgress,
) {
  const workspace = await loadAssignmentWorkspaceStatus(supabase, progress.assignmentId);
  const [downloadRecords, connection] = await Promise.all([
    workspace.state === "ready" && workspace.generationId
      ? loadAssignmentDownloads(supabase, progress.assignmentId, workspace.generationId)
      : Promise.resolve([]),
    workspace.hasInstance
      ? loadChallengeConnectionStatus(supabase, progress.assignmentId)
      : Promise.resolve(null),
  ]);
  const downloads = downloadRecords.map((download) => ({
    ...download,
    href: routes.courseAssignmentDownload.path({
      courseRouteKey,
      assignmentKey: progress.assignmentKey,
      outputId: download.outputId,
    }),
  }));
  return { workspace, downloads, connection };
}

export const GET: APIRoute = async (context) => {
  const courseRouteKey = parseCourseRouteParam(context.params);
  if (!courseRouteKey) return jsonResponse({ error: "course_not_found" }, 404);
  const authorized = await requireCourseMembership(context, courseRouteKey);
  if (authorized instanceof Response) return authorized;
  const offeringKey = authorized.membership.offeringKey;
  const assignmentKey = assignmentKeySchema.safeParse(
    new URL(context.request.url).searchParams.get("assignmentKey"),
  );
  if (!assignmentKey.success) {
    return jsonResponse({ error: "invalid_assignment_workspace_request" }, 400);
  }

  try {
    const progress = await loadAssignmentProgress(
      authorized.supabase,
      offeringKey,
      assignmentKey.data,
    );
    return markPrivateNoStore(
      jsonResponse(await loadWorkspaceResponse(authorized.supabase, courseRouteKey, progress)),
    );
  } catch (error) {
    return mapAssignmentError(error);
  }
};

export const POST: APIRoute = async (context) => {
  const originError = requireSameOriginJson(context.request);
  if (originError) return originError;
  const courseRouteKey = parseCourseRouteParam(context.params);
  if (!courseRouteKey) return jsonResponse({ error: "course_not_found" }, 404);
  const authorized = await requireCourseMembership(context, courseRouteKey);
  if (authorized instanceof Response) return authorized;
  const offeringKey = authorized.membership.offeringKey;
  const body = await readBoundedJson(context.request, 1_024);
  if ("response" in body) return body.response;
  const mutation = assignmentWorkspaceMutationSchema.safeParse(body.data);
  if (!mutation.success) {
    return jsonResponse({ error: "invalid_assignment_workspace_request" }, 400);
  }

  try {
    const progress = await loadAssignmentProgress(
      authorized.supabase,
      offeringKey,
      mutation.data.assignmentKey,
    );
    if (mutation.data.action === "start") {
      await requestAssignmentWorkspace(
        authorized.supabase,
        progress.assignmentId,
        progress.assignmentVersion,
        mutation.data.idempotencyKey,
      );
      return markPrivateNoStore(
        jsonResponse(await loadWorkspaceResponse(authorized.supabase, courseRouteKey, progress)),
      );
    }

    const workspace = await loadAssignmentWorkspaceStatus(
      authorized.supabase,
      progress.assignmentId,
    );
    if (!workspace.hasInstance) {
      return jsonResponse({ error: "assignment_has_no_remote_instance" }, 409);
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
