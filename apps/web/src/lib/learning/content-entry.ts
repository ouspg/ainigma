import { getEntry } from "astro:content";
import { courseEntryIdCandidates } from "./content-entry-id";
import { isPublishedCourseDefinitionSlug, type CourseEntry } from "./course-manifest";

/** Load only the requested authored MDX entry after manifest publication checks. */
export async function getPublishedCourseEntry(id: string): Promise<CourseEntry | undefined> {
  const candidateIds = courseEntryIdCandidates(id);
  const courseDefinitionSlug = candidateIds[0]?.split("/")[0] ?? "";
  if (!isPublishedCourseDefinitionSlug(courseDefinitionSlug)) return undefined;

  for (const candidateId of candidateIds) {
    const entry = await getEntry("courses", candidateId);
    if (entry) return entry as CourseEntry;
  }

  return undefined;
}
