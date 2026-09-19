import type { SupabaseClient } from "@supabase/supabase-js";
import { z } from "astro/zod";
import type { CourseOfferingReference } from "../auth/course-access";
import type { Database } from "../supabase/database.types";
import { exhaustiveStringEnumSchema, type PublicRpcRow } from "../supabase/rpc-contract";
import type { CourseOfferingKey } from "./identifiers";
import {
  courseDefinitionKeySchema,
  courseDefinitionReleaseIdSchema,
  courseOfferingKeySchema,
} from "./identifier-schemas";
import type { CourseStatus } from "./types";

type DatabaseProgressStatus = PublicRpcRow<"get_my_course_progress">["progress_status"];

const databaseProgressStatusSchema = exhaustiveStringEnumSchema<DatabaseProgressStatus>()([
  "not_started",
  "in_progress",
  "completed",
]);
const fractionPartSchema = z.string().regex(/^(0|[1-9]\d*)$/);
const positiveFractionPartSchema = z.string().regex(/^[1-9]\d*$/);

const workspaceResponseSchema = z.strictObject({
  as_of: z.iso.datetime({ offset: true }),
  courses: z.array(
    z.strictObject({
      offering_key: courseOfferingKeySchema,
      course_definition_key: courseDefinitionKeySchema,
      course_definition_release_id: courseDefinitionReleaseIdSchema,
      starts_at: z.iso.datetime({ offset: true }).nullable(),
      ends_at: z.iso.datetime({ offset: true }).nullable(),
      required_activities_completed: z.number().int().nonnegative(),
      required_activities_total: z.number().int().nonnegative(),
      earned_points_numerator: fractionPartSchema,
      earned_points_denominator: positiveFractionPartSchema,
      available_points_numerator: fractionPartSchema,
      available_points_denominator: positiveFractionPartSchema,
      progress_percent: z.number().int().min(0).max(100).nullable(),
      progress_status: databaseProgressStatusSchema,
    }),
  ),
  announcements: z.array(
    z.strictObject({
      id: z.uuid(),
      offering_key: courseOfferingKeySchema,
      title: z.string().trim().min(1).max(240),
      published_at: z.iso.datetime({ offset: true }),
    }),
  ),
  // Reserved arrays fail closed until their durable event projections exist.
  agenda: z.array(z.never()),
  activity: z.array(z.never()),
});

export interface CourseOfferingSnapshot extends CourseOfferingReference {
  readonly startDate: string | null;
  readonly endDate: string | null;
  readonly progress: number;
  readonly status: CourseStatus;
  readonly earnedPoints: number;
  readonly availablePoints: number;
  readonly completedActivities: number;
  readonly totalActivities: number;
}

export interface LearningAnnouncementSnapshot {
  readonly id: string;
  readonly offeringKey: CourseOfferingKey;
  readonly title: string;
  readonly publishedAt: string;
}

export interface LearningSnapshot {
  readonly asOf: string;
  readonly courseOfferings: readonly CourseOfferingSnapshot[];
  readonly announcements: readonly LearningAnnouncementSnapshot[];
}

function courseStatus(status: DatabaseProgressStatus): CourseStatus {
  switch (status) {
    case "not_started":
      return "not-started";
    case "in_progress":
      return "in-progress";
    case "completed":
      return "completed";
  }
}

function fraction(numerator: string, denominator: string): number {
  const value = Number(numerator) / Number(denominator);
  if (!Number.isFinite(value)) throw new Error("Learning workspace returned invalid points.");
  return value;
}

export function parseLearningSnapshot(data: unknown): LearningSnapshot {
  const result = workspaceResponseSchema.parse(data);
  return {
    asOf: result.as_of,
    courseOfferings: result.courses.map((course) => ({
      offeringKey: course.offering_key,
      courseDefinitionKey: course.course_definition_key,
      courseDefinitionReleaseId: course.course_definition_release_id,
      startDate: course.starts_at,
      endDate: course.ends_at,
      progress: course.progress_percent ?? 0,
      status: courseStatus(course.progress_status),
      earnedPoints: fraction(course.earned_points_numerator, course.earned_points_denominator),
      availablePoints: fraction(
        course.available_points_numerator,
        course.available_points_denominator,
      ),
      completedActivities: course.required_activities_completed,
      totalActivities: course.required_activities_total,
    })),
    announcements: result.announcements.map((announcement) => ({
      id: announcement.id,
      offeringKey: announcement.offering_key,
      title: announcement.title,
      publishedAt: announcement.published_at,
    })),
  };
}

export async function loadLearningSnapshot(
  supabase: SupabaseClient<Database>,
): Promise<LearningSnapshot> {
  const { data, error } = await supabase.rpc("get_my_learning_workspace");
  if (error) throw new Error("Unable to load the learning workspace.", { cause: error });
  return parseLearningSnapshot(data);
}
