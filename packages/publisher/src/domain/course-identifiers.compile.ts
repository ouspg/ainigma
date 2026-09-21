import {
  authUserIdSchema,
  courseDefinitionKeySchema,
  courseOfferingIdSchema,
  courseOfferingKeySchema,
  type AuthUserId,
  type CourseDefinitionKey,
  type CourseOfferingId,
  type CourseOfferingKey,
} from "./course-identifiers.ts";

/**
 * Compile-time fixtures for the identity brands. `tsconfig.json` includes
 * `src`, so `tsc --noEmit` checks every case below, and each negative case
 * carries the reason it must fail.
 */

export function offeringKeyFromParsedKey(key: CourseOfferingKey): CourseOfferingKey {
  return key;
}

export function definitionKeyFromParsedKey(key: CourseDefinitionKey): CourseDefinitionKey {
  return key;
}

export function offeringIdFromParsedId(id: CourseOfferingId): CourseOfferingId {
  return id;
}

export function authUserIdFromParsedId(id: AuthUserId): AuthUserId {
  return id;
}

/** Identities that happen to share a representation are still not interchangeable. */
export function offeringKeyFromDefinitionKey(key: CourseDefinitionKey): CourseOfferingKey {
  // @ts-expect-error - a course definition key is not an offering key
  return key;
}

export function authUserIdFromOfferingId(id: CourseOfferingId): AuthUserId {
  // @ts-expect-error - an offering id is not an Auth user id
  return id;
}

export function offeringIdFromAuthUserId(id: AuthUserId): CourseOfferingId {
  // @ts-expect-error - an Auth user id is not an offering id
  return id;
}

/** A raw string must be parsed before it becomes an identity. */
export function offeringKeyFromString(value: string): CourseOfferingKey {
  // @ts-expect-error - a raw string has not been validated as an offering key
  return value;
}

export function authUserIdFromString(value: string): AuthUserId {
  // @ts-expect-error - a raw string has not been validated as an Auth user id
  return value;
}

/** The schemas are the only way across that boundary. */
export const parsedOfferingKey: CourseOfferingKey = courseOfferingKeySchema.parse("test-course-a");
export const parsedDefinitionKey: CourseDefinitionKey =
  courseDefinitionKeySchema.parse("test-course-a");
export const parsedOfferingId: CourseOfferingId = courseOfferingIdSchema.parse(
  "70000000-0000-0000-0000-000000000001",
);
export const parsedAuthUserId: AuthUserId = authUserIdSchema.parse(
  "50000000-0000-0000-0000-000000000001",
);
