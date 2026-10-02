import { z } from "astro/zod";
import type { SupabaseClient } from "@supabase/supabase-js";
import { type CourseRouteKey, buildCourseRouteKey, findOfferingForRouteKey } from "./identifiers";
import {
  courseDefinitionKeySchema,
  courseDefinitionReleaseIdSchema,
  courseOfferingKeySchema,
} from "./identifier-schemas";
import type { Database } from "@ainigma/supabase-types/public";
import { exhaustiveStringEnumSchema, type PublicRpcRow } from "../supabase/rpc-contract";
import { throwPublicRpcError } from "../supabase/rpc-error";

type CourseAccessRequestStatus = PublicRpcRow<"list_my_course_access_requests">["status"];
type CourseMembershipRow = PublicRpcRow<"get_my_course_membership", "course_definition_release_id">;

const courseOfferingRowSchema = z.object({
  offering_key: courseOfferingKeySchema,
  course_definition_key: courseDefinitionKeySchema,
  // A rolling offering may await its first compiler release.
  course_definition_release_id: courseDefinitionReleaseIdSchema.nullable(),
}) satisfies z.ZodType<
  CourseMembershipRow &
    Pick<
      PublicRpcRow<"list_available_courses", "course_definition_release_id">,
      keyof CourseMembershipRow
    >
>;
const courseOfferingReferenceSchema = courseOfferingRowSchema.transform((row) => ({
  offeringKey: row.offering_key,
  courseDefinitionKey: row.course_definition_key,
  courseDefinitionReleaseId: row.course_definition_release_id,
}));
const membershipResponseSchema = z.array(courseOfferingReferenceSchema).max(1);

const courseAccessRequestStatusSchema = exhaustiveStringEnumSchema<CourseAccessRequestStatus>()([
  "pending",
  "approved",
  "rejected",
  "cancelled",
]);

const availableCourseResponseSchema = z.array(courseOfferingReferenceSchema);

const accessRequestResponseSchema = z.array(
  (
    z.object({
      offering_key: courseOfferingKeySchema,
      course_definition_key: courseDefinitionKeySchema,
      status: courseAccessRequestStatusSchema,
    }) satisfies z.ZodType<
      Pick<
        PublicRpcRow<"list_my_course_access_requests">,
        "offering_key" | "course_definition_key" | "status"
      >
    >
  ).transform((row) => ({
    offeringKey: row.offering_key,
    courseDefinitionKey: row.course_definition_key,
    status: row.status,
  })),
);

export type CourseOfferingReference = z.output<typeof courseOfferingReferenceSchema>;
export type CourseMembership = CourseOfferingReference;
export type AvailableCourseOffering = CourseOfferingReference;
export type CourseAccessRequest = z.output<typeof accessRequestResponseSchema>[number];

export type CourseAccessState = "anonymous" | "empty" | "pending" | "accepted";

export async function listAvailableCourseOfferings(
  supabase: SupabaseClient<Database>,
): Promise<AvailableCourseOffering[]> {
  const { data, error } = await supabase.rpc("list_available_courses");
  if (error) throw new Error("Unable to load the published course catalog.", { cause: error });

  return availableCourseResponseSchema.parse(data);
}

export async function loadCourseMembership(
  supabase: SupabaseClient<Database>,
  courseRouteKey: CourseRouteKey,
): Promise<CourseMembership | null> {
  const { data, error } = await supabase.rpc("get_my_course_membership", {
    p_course_route_key: courseRouteKey,
  });
  if (error) throwPublicRpcError("Unable to load course membership.", error);
  const course = membershipResponseSchema.parse(data)[0];
  if (!course) return null;
  if (buildCourseRouteKey(course.courseDefinitionKey, course.offeringKey) !== courseRouteKey) {
    throw new Error("Course membership returned a different route identity.");
  }
  return course;
}

export async function listCourseAccessRequests(
  supabase: SupabaseClient<Database>,
): Promise<CourseAccessRequest[]> {
  const { data, error } = await supabase.rpc("list_my_course_access_requests");
  if (error) throw new Error("Unable to load course access requests.", { cause: error });
  return parseCourseAccessRequests(data);
}

export function parseCourseAccessRequests(data: unknown): CourseAccessRequest[] {
  return accessRequestResponseSchema.parse(data);
}

export function getCourseAccessState(
  memberships: readonly CourseMembership[],
  requests: readonly CourseAccessRequest[],
  courseRouteKey: CourseRouteKey,
): Exclude<CourseAccessState, "anonymous"> {
  const membership = findOfferingForRouteKey(memberships, courseRouteKey);
  if (membership) return "accepted";

  const hasPendingRequest = requests.some(
    (request) =>
      buildCourseRouteKey(request.courseDefinitionKey, request.offeringKey) === courseRouteKey &&
      (request.status === "pending" || request.status === "approved"),
  );

  return hasPendingRequest ? "pending" : "empty";
}
