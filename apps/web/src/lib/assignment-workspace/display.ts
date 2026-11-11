import type { AppMessages, Locale } from "../i18n";
import type {
  AssignmentWorkspaceAnswerResponse,
  AssignmentWorkspaceResponse,
  AssignmentWorkspaceStatus,
} from "./contract";

/** Pure presentation rules for the assignment workspace island. */
export type WorkspaceCopy = AppMessages["assignmentWorkspace"];
export type AnswerKind = "answer" | "flag";

export function formatBytes(value: number): string {
  if (value < 1024) return `${value} B`;
  if (value < 1024 * 1024) return `${Math.floor(value / 1024)} KiB`;
  return `${Math.floor(value / (1024 * 1024))} MiB`;
}

export function formatCopy(
  template: string,
  values: Readonly<Record<string, string | number>>,
): string {
  return template.replace(/\{([^}]+)\}/g, (_, key: string) => String(values[key] ?? ""));
}

/** States `tokens` per `seconds` in lowest terms, so 6 per 60 s reads as 1 per 10 s. */
export function formatRefillRate(
  burst: number,
  tokens: number,
  seconds: number,
  template: string,
): string {
  let divisor = tokens;
  let remainder = seconds;
  while (remainder !== 0) {
    [divisor, remainder] = [remainder, divisor % remainder];
  }
  return formatCopy(template, { burst, tokens: tokens / divisor, seconds: seconds / divisor });
}

export function formatTimestamp(value: string, locale: Locale): string {
  return new Intl.DateTimeFormat(locale === "fi" ? "fi-FI" : "en", {
    dateStyle: "medium",
    timeStyle: "short",
  }).format(new Date(value));
}

export function connectionOutcomeLabel(outcome: string, copy: WorkspaceCopy): string {
  return outcome in copy.outcome
    ? copy.outcome[outcome as keyof typeof copy.outcome]
    : copy.outcome.other;
}

export function failureMessage(
  code: string | null,
  hasInstance: boolean,
  copy: WorkspaceCopy,
): string {
  switch (code) {
    case "artifact_build_failed":
      return hasInstance ? copy.failure.labFiles : copy.failure.assignmentFiles;
    case "instance_provision_failed":
      return copy.failure.environment;
    default:
      return hasInstance ? copy.failure.lab : copy.failure.assignmentFiles;
  }
}

function workspaceLabel(
  workspace: AssignmentWorkspaceStatus | null,
  isUnavailable: boolean,
  copy: WorkspaceCopy,
): string {
  if (isUnavailable) return copy.state.unavailable;
  if (!workspace) return copy.state.loading;
  switch (workspace.state) {
    case "not_started":
      return copy.state.notStarted;
    case "building":
      return workspace.hasInstance ? copy.state.preparingLabFiles : copy.state.preparingFiles;
    case "waiting_for_capacity":
      return copy.state.waitingForCapacity;
    case "provisioning":
      return copy.state.startingEnvironment;
    case "ready":
      return workspace.hasInstance ? copy.state.labReady : copy.state.filesReady;
    case "stopping":
      return copy.state.stopping;
    case "stopped":
      return copy.state.stopped;
    case "failed":
      return copy.state.failed;
  }
}

export function assignmentWorkspaceDisplayState(
  response: AssignmentWorkspaceResponse | null,
  isUnavailable: boolean,
  isLoading: boolean,
  copy: WorkspaceCopy,
) {
  const workspace = response?.workspace ?? null;
  const isCompleted = !isUnavailable && response?.progress.status === "completed";
  const isWorkspaceReady = !isUnavailable && workspace?.state === "ready";
  return {
    isCompleted,
    isWorkspaceReady,
    showAnswerForms:
      isWorkspaceReady &&
      workspace?.generationId != null &&
      (response?.answers.length ?? 0) > 0 &&
      (!isCompleted || response?.answers.some((answer) => !answer.completed) === true),
    label: isCompleted
      ? copy.state.completed
      : isLoading
        ? copy.state.loading
        : workspaceLabel(workspace, isUnavailable, copy),
    canStart:
      !isUnavailable &&
      !isCompleted &&
      response?.progress.generationLocked !== true &&
      (workspace?.state === "not_started" ||
        workspace?.state === "stopped" ||
        workspace?.state === "failed"),
    statusVariant:
      isCompleted || isWorkspaceReady
        ? ("success" as const)
        : isUnavailable || workspace?.state === "failed"
          ? ("error" as const)
          : ("neutral" as const),
  };
}

export function startLabel(
  workspace: AssignmentWorkspaceStatus | null,
  copy: WorkspaceCopy,
): string {
  switch (workspace?.state) {
    case "stopped":
      return workspace.hasInstance ? copy.restartLab : copy.prepareNewFiles;
    case "failed":
      return copy.retry;
    default:
      return workspace?.hasInstance ? copy.startLab : copy.prepareFiles;
  }
}

export function assignmentWorkspaceSubmissionFeedback(
  response: AssignmentWorkspaceResponse | null,
  submission: AssignmentWorkspaceAnswerResponse | null,
  answerKind: AnswerKind,
  copy: WorkspaceCopy,
): { title: string; description?: string } | null {
  const isCompleted = response?.progress.status === "completed";
  if (
    submission?.verdict === "correct" &&
    submission.generationId === response?.workspace.generationId &&
    response.answers.some((answer) => answer.subpartKey === submission.subpartKey)
  ) {
    return {
      title: answerKind === "flag" ? copy.answer.correctFlag : copy.answer.correctAnswer,
      description: isCompleted ? copy.answer.taskCompleted : copy.answer.partCompleted,
    };
  }
  return isCompleted ? { title: copy.answer.taskCompleted } : null;
}

/**
 * Subparts the server reports as complete, plus correct verdicts confirmed in this
 * session for the current generation that a refresh has not reflected yet.
 */
export function completedSubparts(
  answers: AssignmentWorkspaceResponse["answers"],
  submissions: readonly AssignmentWorkspaceAnswerResponse[],
  generationId: string | null | undefined,
): string[] {
  const completed = new Set(
    answers.filter((answer) => answer.completed).map((answer) => answer.subpartKey),
  );
  for (const submission of submissions) {
    if (submission.verdict === "correct" && submission.generationId === generationId) {
      completed.add(submission.subpartKey);
    }
  }
  return [...completed];
}
