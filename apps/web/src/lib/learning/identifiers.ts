export const COURSE_OFFERING_KEY_PATTERN_SOURCE = "^[a-z][a-z0-9-]{2,127}$";
export const COURSE_DEFINITION_KEY_PATTERN_SOURCE = "^[a-z][a-z0-9-]{2,63}$";
export const COURSE_DEFINITION_SLUG_PATTERN_SOURCE = "^[a-z][a-z0-9-]{2,63}$";
export const COURSE_DEFINITION_RELEASE_ID_PATTERN_SOURCE =
  "^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$";

const COURSE_OFFERING_KEY_PATTERN = new RegExp(COURSE_OFFERING_KEY_PATTERN_SOURCE);
const COURSE_DEFINITION_KEY_PATTERN = new RegExp(COURSE_DEFINITION_KEY_PATTERN_SOURCE);
const COURSE_DEFINITION_SLUG_PATTERN = new RegExp(COURSE_DEFINITION_SLUG_PATTERN_SOURCE);
const COURSE_DEFINITION_RELEASE_ID_PATTERN = new RegExp(
  COURSE_DEFINITION_RELEASE_ID_PATTERN_SOURCE,
  "i",
);

declare const courseOfferingKeyBrand: unique symbol;
declare const courseRouteKeyBrand: unique symbol;
declare const courseDefinitionKeyBrand: unique symbol;
declare const courseDefinitionSlugBrand: unique symbol;
declare const courseDefinitionReleaseIdBrand: unique symbol;

/** Short term or cohort key, unique within a course definition. */
export type CourseOfferingKey = string & {
  readonly [courseOfferingKeyBrand]: "CourseOfferingKey";
};

/** Unique course selector derived from a definition and its stored offering key. */
export type CourseRouteKey = string & {
  readonly [courseRouteKeyBrand]: "CourseRouteKey";
};

/** Immutable identity of one reusable Git/MDX course definition. */
export type CourseDefinitionKey = string & {
  readonly [courseDefinitionKeyBrand]: "CourseDefinitionKey";
};

/** Mutable directory identifier for one reusable authored course definition. */
export type CourseDefinitionSlug = string & {
  readonly [courseDefinitionSlugBrand]: "CourseDefinitionSlug";
};

/** Database identity of one exact compiler-built course-definition release. */
export type CourseDefinitionReleaseId = string & {
  readonly [courseDefinitionReleaseIdBrand]: "CourseDefinitionReleaseId";
};

export function isCourseOfferingKey(value: string): value is CourseOfferingKey {
  return COURSE_OFFERING_KEY_PATTERN.test(value);
}

export function parseCourseOfferingKey(value: string): CourseOfferingKey {
  if (!isCourseOfferingKey(value)) {
    throw new Error(`Invalid course offering key: ${value}`);
  }
  return value;
}

export function buildCourseRouteKey(
  courseDefinitionKey: CourseDefinitionKey,
  offeringKey: CourseOfferingKey,
): CourseRouteKey {
  return `${courseDefinitionKey}-${offeringKey}` as CourseRouteKey;
}

export function isCourseRouteKey(value: string): value is CourseRouteKey {
  return /^[a-z][a-z0-9-]{6,192}$/.test(value);
}

export function parseCourseRouteKey(value: string): CourseRouteKey {
  if (!isCourseRouteKey(value)) {
    throw new Error(`Invalid course route key: ${value}`);
  }
  return value;
}

export function findOfferingForRouteKey<
  T extends { courseDefinitionKey: CourseDefinitionKey; offeringKey: CourseOfferingKey },
>(offerings: readonly T[], key: CourseRouteKey): T | null {
  return (
    offerings.find(
      (offering) => buildCourseRouteKey(offering.courseDefinitionKey, offering.offeringKey) === key,
    ) ?? null
  );
}

export function isCourseDefinitionKey(value: string): value is CourseDefinitionKey {
  return COURSE_DEFINITION_KEY_PATTERN.test(value);
}

export function parseCourseDefinitionKey(value: string): CourseDefinitionKey {
  if (!isCourseDefinitionKey(value)) {
    throw new Error(`Invalid course definition key: ${value}`);
  }
  return value;
}

export function isCourseDefinitionSlug(value: string): value is CourseDefinitionSlug {
  return COURSE_DEFINITION_SLUG_PATTERN.test(value);
}

export function parseCourseDefinitionSlug(value: string): CourseDefinitionSlug {
  if (!isCourseDefinitionSlug(value)) {
    throw new Error(`Invalid course definition slug: ${value}`);
  }
  return value;
}

export function isCourseDefinitionReleaseId(value: string): value is CourseDefinitionReleaseId {
  return COURSE_DEFINITION_RELEASE_ID_PATTERN.test(value);
}

export function parseCourseDefinitionReleaseId(value: string): CourseDefinitionReleaseId {
  if (!isCourseDefinitionReleaseId(value)) {
    throw new Error(`Invalid course definition release ID: ${value}`);
  }
  return value;
}

/** A published assignment key. Kept zod-free so browser islands can check it cheaply. */
export function isAssignmentKey(value: string): boolean {
  return /^[a-z][a-z0-9_-]{2,127}$/.test(value);
}

/** One answer subpart of an assignment. */
export function isSubpartKey(value: string): boolean {
  return /^[a-z][a-z0-9_-]{0,63}$/.test(value);
}
