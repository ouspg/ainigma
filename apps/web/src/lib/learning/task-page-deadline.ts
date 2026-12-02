import type { AvailableCourseOffering } from "./course-access";
import type { TaskWorkspaceDefinition } from "./course-frontmatter";
import type { LearningTaskSnapshot, LearningSnapshot } from "./repository";

/**
 * One deadline for a whole task page. Published parts of a task belong to
 * the same category, which owns a single deadline, so a page never shows
 * per-part deadlines.
 */
export interface TaskPageDeadline {
  readonly effectiveDeadline: string | null;
}

function pageTask(
  learning: LearningSnapshot,
  offering: AvailableCourseOffering,
  taskKey: string,
): LearningTaskSnapshot | undefined {
  return learning.tasks.find(
    (task) =>
      task.taskKey === taskKey &&
      task.courseDefinitionKey === offering.courseDefinitionKey &&
      task.offeringKey === offering.offeringKey,
  );
}

/**
 * Resolve the single deadline of a task page, or nothing when the page has
 * no such deadline. Every published part must report the same deadline: one
 * category owns one deadline, so an offering that mixes groups on one page
 * has no page deadline at all rather than one part's value presented as the task's.
 */
export function taskPageDeadline(
  learning: LearningSnapshot,
  offering: AvailableCourseOffering,
  workspaces: readonly TaskWorkspaceDefinition[],
): TaskPageDeadline | undefined {
  const pageTasks = workspaces.map((workspace) => pageTask(learning, offering, workspace.taskKey));

  const [deadline, ...otherDeadlines] = pageTasks;
  if (
    !deadline ||
    otherDeadlines.some((other) => other?.effectiveDeadline !== deadline.effectiveDeadline)
  ) {
    return undefined;
  }
  return { effectiveDeadline: deadline.effectiveDeadline };
}
