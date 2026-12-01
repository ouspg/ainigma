import type { AppPath } from "../routes";
import { COURSE_ASSIGNMENT_FILES } from "./generated/course-files";

/**
 * A repository-owned file explicitly exposed by an assignment.
 *
 * This is deliberately separate from participant-specific artifacts and instance
 * descriptors. Those must come from an authorized runtime response and must
 * not be added to the build-time course manifest or streaming endpoint.
 */
export interface CourseFile {
  readonly id: string;
  readonly name: string;
  readonly url: AppPath;
  /** Build-generated authored path; it is not accepted from request input. */
  readonly sourcePath: string;
  /** Author-facing label; syntax highlighting normalizes this separately. */
  readonly language: string;
  readonly sizeBytes: number;
  /** Build-generated endpoint that loads only this file's preview on demand. */
  readonly previewUrl?: AppPath;
}

export function getCourseAssignmentFiles(entryId: string): readonly CourseFile[] {
  return Object.hasOwn(COURSE_ASSIGNMENT_FILES, entryId)
    ? (COURSE_ASSIGNMENT_FILES[entryId] ?? [])
    : [];
}
