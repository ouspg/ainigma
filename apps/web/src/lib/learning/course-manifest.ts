import type { CollectionEntry } from "astro:content";
import { COURSE_DEFINITIONS as RAW_COURSE_DEFINITIONS } from "./course-manifest.generated";
import {
  isCourseDefinitionSlug,
  parseCourseDefinitionKey,
  parseCourseDefinitionSlug,
  type CourseDefinitionKey,
  type CourseDefinitionSlug,
} from "./identifiers";
import type { CourseDefinition } from "./types";

export type CourseEntry = CollectionEntry<"courses">;

export type PublishedCourseDefinition = Omit<
  CourseDefinition,
  "courseDefinitionSlug" | "courseDefinitionKey"
> & {
  courseDefinitionSlug: CourseDefinitionSlug;
  courseDefinitionKey: CourseDefinitionKey;
};

export const COURSE_DEFINITIONS: PublishedCourseDefinition[] = RAW_COURSE_DEFINITIONS.map(
  (definition) => ({
    ...definition,
    courseDefinitionSlug: parseCourseDefinitionSlug(definition.courseDefinitionSlug),
    courseDefinitionKey: parseCourseDefinitionKey(definition.courseDefinitionKey),
  }),
);

export const COURSE_DEFINITION_BY_KEY = new Map(
  COURSE_DEFINITIONS.map((definition) => [definition.courseDefinitionKey, definition] as const),
);

const PUBLISHED_COURSE_DEFINITION_SLUGS = new Set(
  COURSE_DEFINITIONS.filter((definition) => !definition.draft).map(
    (definition) => definition.courseDefinitionSlug,
  ),
);

export function isPublishedCourseDefinitionSlug(value: string): value is CourseDefinitionSlug {
  return isCourseDefinitionSlug(value) && PUBLISHED_COURSE_DEFINITION_SLUGS.has(value);
}

export function courseDefinitionSlugOf(entry: CourseEntry): CourseDefinitionSlug {
  return parseCourseDefinitionSlug(entry.id.split("/")[0] ?? "");
}

export function courseDefinitionKeyOf(entry: CourseEntry): CourseDefinitionKey {
  if (entry.data.kind !== "course") {
    throw new Error(`Expected course overview entry: ${entry.id}`);
  }
  return parseCourseDefinitionKey(entry.data.courseDefinitionKey);
}

export function getCourseOverview(
  entries: CourseEntry[],
  courseDefinitionSlug: CourseDefinitionSlug,
): CourseEntry | undefined {
  return entries.find(
    (entry) =>
      courseDefinitionSlugOf(entry) === courseDefinitionSlug && entry.data.kind === "course",
  );
}

/** Resolve a mutable content-directory slug to its immutable authored identity. */
export function getCourseDefinitionKey(
  entries: CourseEntry[],
  courseDefinitionSlug: CourseDefinitionSlug,
): CourseDefinitionKey | null {
  const overview = getCourseOverview(entries, courseDefinitionSlug);
  return overview ? courseDefinitionKeyOf(overview) : null;
}
