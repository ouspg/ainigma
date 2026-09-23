import { z } from "astro/zod";
import type { SupabaseClient } from "@supabase/supabase-js";
import {
  type CourseDefinitionKey,
  type CourseDefinitionReleaseId,
  type CourseOfferingKey,
  type CourseRouteKey,
  buildCourseRouteKey,
} from "../learning/identifiers";
import {
  courseDefinitionKeySchema,
  courseDefinitionReleaseIdSchema,
  courseOfferingKeySchema,
} from "../learning/identifier-schemas";
import type { Database } from "@ainigma/supabase-types/public";
import { exhaustiveStringEnumSchema, type PublicRpcRow } from "../supabase/rpc-contract";

type AvailableCourseRow = PublicRpcRow<"list_available_courses">;
type CourseEnrollmentMode = AvailableCourseRow["enrollment_mode"];
type CourseAccessRequestStatus = PublicRpcRow<"list_my_course_access_requests">["status"];

const courseAccessResponseSchema = z.object({
  courses: z.array(
    z.object({
      offering_key: courseOfferingKeySchema,
      course_definition_key: courseDefinitionKeySchema,
      // A rolling offering may await its first compiler release while following
      // the deployed definition selected by course_definition_key.
      course_definition_release_id: courseDefinitionReleaseIdSchema.nullable(),
    }),
  ),
});

const courseEnrollmentModeSchema = exhaustiveStringEnumSchema<CourseEnrollmentMode>()([
  "approval_required",
  "allowlist_auto",
  "closed",
]);
const courseAccessRequestStatusSchema = exhaustiveStringEnumSchema<CourseAccessRequestStatus>()([
  "pending",
  "approved",
  "rejected",
  "cancelled",
]);

const availableCourseResponseSchema = z.array(
  z.object({
    offering_key: courseOfferingKeySchema,
    course_definition_key: courseDefinitionKeySchema,
    // A rolling offering may await its first compiler release while following
    // the deployed definition selected by course_definition_key.
    course_definition_release_id: courseDefinitionReleaseIdSchema.nullable(),
    code: z.string(),
    enrollment_mode: courseEnrollmentModeSchema,
    starts_at: z.string().nullable(),
    ends_at: z.string().nullable(),
    external_url: z.string().nullable(),
  }),
);

const accessRequestResponseSchema = z.array(
  z.object({
    offering_key: courseOfferingKeySchema,
    course_definition_key: courseDefinitionKeySchema,
    status: courseAccessRequestStatusSchema,
  }),
);

export interface CourseOfferingReference {
  offeringKey: CourseOfferingKey;
  courseDefinitionKey: CourseDefinitionKey;
  // Null means this rolling offering has not reached its first compiler release;
  // release-backed assignment data still requires a concrete release.
  courseDefinitionReleaseId: CourseDefinitionReleaseId | null;
}

export type CourseMembership = CourseOfferingReference;

export interface AvailableCourseOffering extends CourseOfferingReference {
  code: string;
  enrollmentMode: CourseEnrollmentMode;
  startsAt: string | null;
  endsAt: string | null;
  externalUrl: string | null;
}

export interface CourseAccessRequest {
  offeringKey: CourseOfferingKey;
  courseDefinitionKey: CourseDefinitionKey;
  status: CourseAccessRequestStatus;
}

export type CourseAccessState = "anonymous" | "empty" | "pending" | "accepted";

export async function listAvailableCourseOfferings(
  supabase: SupabaseClient<Database>,
): Promise<AvailableCourseOffering[]> {
  const { data, error } = await supabase.rpc("list_available_courses");
  if (error) throw new Error("Unable to load the published course catalog.", { cause: error });

  const result = availableCourseResponseSchema.parse(data);
  return result.map((offering) => ({
    offeringKey: offering.offering_key,
    courseDefinitionKey: offering.course_definition_key,
    courseDefinitionReleaseId: offering.course_definition_release_id,
    code: offering.code,
    enrollmentMode: offering.enrollment_mode,
    startsAt: offering.starts_at,
    endsAt: offering.ends_at,
    externalUrl: offering.external_url,
  }));
}

export async function listCourseMemberships(
  supabase: SupabaseClient<Database>,
): Promise<CourseMembership[]> {
  const { data, error } = await supabase.rpc("list_my_courses");
  if (error) throw new Error("Unable to load course memberships.", { cause: error });
  return parseCourseMemberships(data);
}

export async function listCourseAccessRequests(
  supabase: SupabaseClient<Database>,
): Promise<CourseAccessRequest[]> {
  const { data, error } = await supabase.rpc("list_my_course_access_requests");
  if (error) throw new Error("Unable to load course access requests.", { cause: error });
  return parseCourseAccessRequests(data);
}

export function parseCourseMemberships(data: unknown): CourseMembership[] {
  return courseAccessResponseSchema.parse(data).courses.map((course) => ({
    offeringKey: course.offering_key,
    courseDefinitionKey: course.course_definition_key,
    courseDefinitionReleaseId: course.course_definition_release_id,
  }));
}

export function parseCourseAccessRequests(data: unknown): CourseAccessRequest[] {
  return accessRequestResponseSchema.parse(data).map((request) => ({
    offeringKey: request.offering_key,
    courseDefinitionKey: request.course_definition_key,
    status: request.status,
  }));
}

export function getCourseAccessState(
  memberships: readonly CourseMembership[],
  requests: readonly CourseAccessRequest[],
  courseRouteKey: CourseRouteKey,
): Exclude<CourseAccessState, "anonymous"> {
  const membership = findCourseMembership(memberships, courseRouteKey);
  if (membership) return "accepted";

  const hasPendingRequest = requests.some(
    (request) =>
      buildCourseRouteKey(request.courseDefinitionKey, request.offeringKey) === courseRouteKey &&
      (request.status === "pending" || request.status === "approved"),
  );

  return hasPendingRequest ? "pending" : "empty";
}

export function findCourseMembership(
  memberships: readonly CourseMembership[],
  courseRouteKey: CourseRouteKey,
): CourseMembership | null {
  return (
    memberships.find(
      (membership) =>
        buildCourseRouteKey(membership.courseDefinitionKey, membership.offeringKey) ===
        courseRouteKey,
    ) ?? null
  );
}
