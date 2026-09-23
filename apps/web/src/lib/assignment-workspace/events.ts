import type { CourseRouteKey } from "../learning/identifiers";

export const ASSIGNMENT_WORKSPACE_CHANGED_EVENT = "ainigma:assignment-workspace-changed";

export interface AssignmentWorkspaceChangedDetail {
  readonly courseRouteKey: CourseRouteKey;
  readonly assignmentKey: string;
}

export function announceAssignmentWorkspaceChanged(
  courseRouteKey: CourseRouteKey,
  assignmentKey: string,
): void {
  window.dispatchEvent(
    new CustomEvent<AssignmentWorkspaceChangedDetail>(ASSIGNMENT_WORKSPACE_CHANGED_EVENT, {
      detail: { courseRouteKey, assignmentKey },
    }),
  );
}
