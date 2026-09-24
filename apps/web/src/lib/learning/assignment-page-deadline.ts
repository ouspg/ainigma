import type { AvailableCourseOffering } from "../auth/course-access";
import type { AssignmentWorkspaceDefinition } from "./course-frontmatter";
import type { LearningAssignmentSnapshot, LearningSnapshot } from "./repository";

/**
 * One deadline for a whole assignment page. Published parts of a task belong to
 * the same assignment group, which owns a single deadline, so a page never shows
 * per-part deadlines.
 */
export interface AssignmentPageDeadline {
  readonly effectiveDeadline: string | null;
}

function pageAssignment(
  learning: LearningSnapshot,
  offering: AvailableCourseOffering,
  assignmentKey: string,
): LearningAssignmentSnapshot | undefined {
  return learning.assignments.find(
    (assignment) =>
      assignment.assignmentKey === assignmentKey &&
      assignment.courseDefinitionKey === offering.courseDefinitionKey &&
      assignment.offeringKey === offering.offeringKey,
  );
}

/**
 * Resolve the single deadline of an assignment page, or nothing when the page has
 * no such deadline. Every published part must report the same deadline: one
 * assignment group owns one deadline, so an offering that mixes groups on one page
 * has no page deadline at all rather than one part's value presented as the task's.
 */
export function assignmentPageDeadline(
  learning: LearningSnapshot,
  offering: AvailableCourseOffering,
  workspaces: readonly AssignmentWorkspaceDefinition[],
): AssignmentPageDeadline | undefined {
  const pageAssignments = workspaces.map((workspace) =>
    pageAssignment(learning, offering, workspace.assignmentKey),
  );

  const [deadline, ...otherDeadlines] = pageAssignments;
  if (
    !deadline ||
    otherDeadlines.some((other) => other?.effectiveDeadline !== deadline.effectiveDeadline)
  ) {
    return undefined;
  }
  return { effectiveDeadline: deadline.effectiveDeadline };
}
