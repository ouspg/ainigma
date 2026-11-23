import { z } from "astro/zod";
import type { SupabaseClient } from "@supabase/supabase-js";
import { type CourseRouteKey, buildCourseRouteKey } from "./identifiers";
import {
  courseDefinitionKeySchema,
  courseDefinitionReleaseIdSchema,
  courseOfferingKeySchema,
} from "./identifier-schemas";
import type { Database } from "@ainigma/supabase-types/public";
import { exhaustiveStringEnumSchema, type PublicRpcRow } from "../supabase/rpc-contract";
import { throwRpcError } from "../supabase/rpc";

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

type DatabaseCourseAccessState = Database["public"]["Enums"]["course_access_state"];
const courseAccessStateSchema = exhaustiveStringEnumSchema<DatabaseCourseAccessState>()([
  "requestable",
  "enrollment_closed",
  "pending",
  "awaiting_external_access",
  "active",
  "suspended",
  "revoked",
]);

const availableCourseResponseSchema = z.array(courseOfferingReferenceSchema);

export type CourseOfferingReference = z.output<typeof courseOfferingReferenceSchema>;
export type CourseMembership = CourseOfferingReference;
export type AvailableCourseOffering = CourseOfferingReference;
/** The database decides every signed-in state; only "anonymous" is the web's own. */
export type CourseAccessState = "anonymous" | DatabaseCourseAccessState;

export async function listAvailableCourseOfferings(
  supabase: SupabaseClient<Database>,
): Promise<AvailableCourseOffering[]> {
  const { data, error } = await supabase.rpc("list_available_courses");
  if (error) throwRpcError("Unable to load the published course catalog.", error);

  return availableCourseResponseSchema.parse(data);
}

export async function loadCourseMembership(
  supabase: SupabaseClient<Database>,
  courseRouteKey: CourseRouteKey,
): Promise<CourseMembership | null> {
  const { data, error } = await supabase.rpc("get_my_course_membership", {
    p_course_route_key: courseRouteKey,
  });
  if (error) throwRpcError("Unable to load course membership.", error);
  const course = membershipResponseSchema.parse(data)[0];
  if (!course) return null;
  if (buildCourseRouteKey(course.courseDefinitionKey, course.offeringKey) !== courseRouteKey) {
    throw new Error("Course membership returned a different route identity.");
  }
  return course;
}

export async function loadCourseAccessState(
  supabase: SupabaseClient<Database>,
  courseRouteKey: CourseRouteKey,
): Promise<DatabaseCourseAccessState> {
  const { data, error } = await supabase.rpc("get_my_course_access_state", {
    p_course_route_key: courseRouteKey,
  });
  if (error) throwRpcError("Unable to load course access.", error);
  return courseAccessStateSchema.parse(data);
}
