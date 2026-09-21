import type { CollectionEntry } from "astro:content";
import { COURSE_DEFINITIONS as RAW_COURSE_DEFINITIONS } from "./generated/course-manifest";
import {
  isCourseDefinitionSlug,
  parseCourseDefinitionKey,
  parseCourseDefinitionSlug,
  type CourseDefinitionKey,
  type CourseDefinitionSlug,
} from "./identifiers";
import type { CourseDefinition } from "./types";

export type CourseEntry = CollectionEntry<"courses">;
export type CourseEntryKind = CourseEntry["data"]["kind"];

export type PublishedCourseDefinition = Omit<
  CourseDefinition,
  "courseDefinitionSlug" | "courseDefinitionKey"
> & {
  courseDefinitionSlug: CourseDefinitionSlug;
  courseDefinitionKey: CourseDefinitionKey;
};

export const COURSE_DEFINITIONS: readonly PublishedCourseDefinition[] = RAW_COURSE_DEFINITIONS.map(
  (definition) => ({
    ...definition,
    courseDefinitionSlug: parseCourseDefinitionSlug(definition.courseDefinitionSlug),
    courseDefinitionKey: parseCourseDefinitionKey(definition.courseDefinitionKey),
  }),
);

export const COURSE_DEFINITION_BY_KEY: ReadonlyMap<CourseDefinitionKey, PublishedCourseDefinition> =
  new Map(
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
