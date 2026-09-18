import { getEntry } from "astro:content";
import { canonicalCourseEntryId } from "./content-entry-id";
import { isPublishedCourseDefinitionSlug, type CourseEntry } from "./course-manifest";

/** Load only the requested authored MDX entry after manifest publication checks. */
export async function getPublishedCourseEntry(id: string): Promise<CourseEntry | undefined> {
  const entryId = canonicalCourseEntryId(id);
  const courseDefinitionSlug = entryId.split("/")[0] ?? "";
  if (!isPublishedCourseDefinitionSlug(courseDefinitionSlug)) return undefined;

  return ((await getEntry("courses", entryId)) as CourseEntry | undefined | null) ?? undefined;
}
