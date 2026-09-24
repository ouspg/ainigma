export function assignmentWorkspaceAnchor(assignmentKey: string): string {
  return `assignment-workspace-${assignmentKey}`;
}

export function assignmentWorkspaceNavigationAnchor(
  assignmentKey: string,
  placement: "after-content" | "inline",
  workspaceCount: number,
): string {
  return workspaceCount === 1 && placement === "after-content"
    ? "assignment-workspace"
    : assignmentWorkspaceAnchor(assignmentKey);
}

export function assignmentPageStatusNavId(assignmentKey: string): string {
  return `assignment-page-status-nav-${assignmentKey}`;
}

/** The assignment-page stats row that receives the page's single deadline box. */
export function assignmentPageDeadlineTargetId(assignmentKey: string): string {
  return `assignment-page-deadline-${assignmentKey}`;
}
