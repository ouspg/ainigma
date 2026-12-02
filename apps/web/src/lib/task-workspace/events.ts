import type { CourseRouteKey } from "../learning/identifiers";

export const TASK_WORKSPACE_CHANGED_EVENT = "ainigma:task-workspace-changed";

export interface TaskWorkspaceChangedDetail {
  readonly courseRouteKey: CourseRouteKey;
  readonly taskKey: string;
}

export function announceTaskWorkspaceChanged(
  courseRouteKey: CourseRouteKey,
  taskKey: string,
): void {
  window.dispatchEvent(
    new CustomEvent<TaskWorkspaceChangedDetail>(TASK_WORKSPACE_CHANGED_EVENT, {
      detail: { courseRouteKey, taskKey },
    }),
  );
}
