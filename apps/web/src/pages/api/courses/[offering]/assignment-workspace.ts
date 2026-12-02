import type { APIRoute } from "astro";
import {
  loadTaskDownloads,
  loadTaskWorkspaceStatus,
  loadIngressConnectionStatus,
  requestTaskInstanceControl,
  requestTaskWorkspace,
  revealIngressTicket,
  rotateIngressTicket,
} from "../../../../lib/task-workspace/repository";
import { taskWorkspaceMutationSchema } from "../../../../lib/task-workspace/contract";
import { taskKeySchema } from "../../../../lib/learning/identifier-schemas";
import { jsonResponse, mapRpcError, requireEndpointRequest } from "../../../../lib/http/endpoint";
import { readBoundedJson } from "../../../../lib/http/request-body";
import { loadTaskProgress, submitTaskAnswer } from "../../../../lib/progress/task-progress";
import { routes } from "../../../../lib/routes";
import type { CourseRouteKey } from "../../../../lib/learning/identifiers";

type WorkspaceSupabaseClient = Parameters<typeof loadTaskWorkspaceStatus>[0];
type TaskProgress = Awaited<ReturnType<typeof loadTaskProgress>>;

async function loadWorkspaceResponse(
  supabase: WorkspaceSupabaseClient,
  courseRouteKey: CourseRouteKey,
  progress: TaskProgress,
) {
  const workspace = await loadTaskWorkspaceStatus(supabase, progress.taskId);
  if (
    workspace.taskId !== progress.taskId ||
    workspace.taskKey !== progress.taskKey ||
    workspace.taskVersion !== progress.taskVersion
  ) {
    throw new Error("The assignment service returned a mismatched workspace result.");
  }
  const [downloadRecords, connection] = await Promise.all([
    workspace.state === "ready" && workspace.generationId
      ? loadTaskDownloads(supabase, progress.taskId, workspace.generationId)
      : Promise.resolve([]),
    workspace.hasInstance
      ? loadIngressConnectionStatus(supabase, progress.taskId)
      : Promise.resolve(null),
  ]);
  const downloads = downloadRecords.map((download) => ({
    ...download,
    href: routes.courseTaskDownload.path({
      courseRouteKey,
      taskKey: progress.taskKey,
      outputId: download.outputId,
    }),
  }));
  const answers = progress.answerStages.map((stageKey) => ({
    stageKey,
    completed: progress.completedSteps.includes(stageKey),
  }));
  return {
    workspace,
    progress: {
      status: progress.status,
      effectiveDeadline: progress.effectiveDeadline,
      generationLocked: progress.generationLocked,
    },
    downloads,
    answers,
    connection,
  };
}

export const GET: APIRoute = async (context) => {
  const authorized = requireEndpointRequest(context, "courseTaskWorkspace");
  const { courseRouteKey } = authorized.params;
  const taskKey = taskKeySchema.safeParse(context.url.searchParams.get("taskKey"));
  if (!taskKey.success) {
    return jsonResponse({ error: "invalid_task_workspace_request" }, 400);
  }

  try {
    const progress = await loadTaskProgress(authorized.supabase, courseRouteKey, taskKey.data);
    return jsonResponse(await loadWorkspaceResponse(authorized.supabase, courseRouteKey, progress));
  } catch (error) {
    return mapRpcError(error, context);
  }
};

export const POST: APIRoute = async (context) => {
  const authorized = requireEndpointRequest(context, "courseTaskWorkspace");
  const { courseRouteKey } = authorized.params;
  const body = await readBoundedJson(context.request, 256 * 1_024);
  if ("response" in body) return body.response;
  const mutation = taskWorkspaceMutationSchema.safeParse(body.data);
  if (!mutation.success) {
    return jsonResponse({ error: "invalid_task_workspace_request" }, 400);
  }

  try {
    const progress = await loadTaskProgress(
      authorized.supabase,
      courseRouteKey,
      mutation.data.taskKey,
    );
    if (mutation.data.action === "start") {
      await requestTaskWorkspace(
        authorized.supabase,
        progress.taskId,
        progress.taskVersion,
        mutation.data.idempotencyKey,
      );
      return jsonResponse(
        await loadWorkspaceResponse(authorized.supabase, courseRouteKey, progress),
      );
    }

    if (mutation.data.action === "stop" || mutation.data.action === "restart") {
      const workspace = await loadTaskWorkspaceStatus(authorized.supabase, progress.taskId);
      if (
        workspace.taskId !== progress.taskId ||
        workspace.taskKey !== progress.taskKey ||
        !workspace.hasInstance ||
        workspace.instanceId !== mutation.data.instanceId
      ) {
        return jsonResponse({ error: "instance_changed" }, 409);
      }
      await requestTaskInstanceControl(
        authorized.supabase,
        mutation.data.action,
        mutation.data.instanceId,
        mutation.data.idempotencyKey,
      );
      return jsonResponse(
        await loadWorkspaceResponse(authorized.supabase, courseRouteKey, progress),
      );
    }

    if (mutation.data.action === "submit_answer") {
      if (!progress.answerStages.includes(mutation.data.stageKey)) {
        return jsonResponse({ error: "task_stage_not_found" }, 404);
      }
      const answer = await submitTaskAnswer(authorized.supabase, {
        taskId: progress.taskId,
        answer: mutation.data.value,
        idempotencyKey: mutation.data.idempotencyKey,
        stageKey: mutation.data.stageKey,
      });
      if (answer.taskId !== progress.taskId || answer.stageKey !== mutation.data.stageKey) {
        throw new Error("The assignment service returned a mismatched answer result.");
      }
      return jsonResponse({
        stageKey: answer.stageKey,
        generationId: answer.generationId,
        verdict: answer.verdict,
      });
    }

    const workspace = await loadTaskWorkspaceStatus(authorized.supabase, progress.taskId);
    if (!workspace.hasInstance) {
      return jsonResponse({ error: "task_has_no_remote_instance" }, 409);
    }

    // Ticket RPCs deliberately remain account-scoped and reusable. Loading
    // progress above binds this request to a task in the offering.
    const ticket =
      mutation.data.action === "reveal"
        ? await revealIngressTicket(authorized.supabase)
        : await rotateIngressTicket(authorized.supabase, mutation.data.expectedGeneration);
    return jsonResponse({ ticket });
  } catch (error) {
    return mapRpcError(error, context);
  }
};
