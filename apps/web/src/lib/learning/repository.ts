import type { SupabaseClient } from "@supabase/supabase-js";
import { z } from "astro/zod";
import type { CourseOfferingReference } from "../learning/course-access";
import type { Database } from "@ainigma/supabase-types/public";
import type { Tables as PrivateTables } from "@ainigma/supabase-types/private";
import { exhaustiveStringEnumSchema, type PublicRpcRow } from "../supabase/rpc-contract";
import { throwRpcError } from "../supabase/rpc";
import type { CourseDefinitionKey, CourseOfferingKey } from "./identifiers";
import {
  courseDefinitionKeySchema,
  courseDefinitionReleaseIdSchema,
  courseOfferingKeySchema,
} from "./identifier-schemas";
import type { CourseStatus } from "./types";

type DatabaseProgressStatus = PublicRpcRow<"get_my_course_progress">["progress_status"];
type ActivityEventRow = PrivateTables<{ schema: "private" }, "participant_activity_events">;
type DatabaseActivityKind = ActivityEventRow["event_kind"];
const ACTIVITY_PAGE_SIZE = 50;
type DatabaseActivityRow = PublicRpcRow<"list_my_activity", "assignment_id" | "assignment_key">;

const databaseProgressStatusSchema = exhaustiveStringEnumSchema<DatabaseProgressStatus>()([
  "not_started",
  "in_progress",
  "completed",
]);
const databaseActivityKindSchema = exhaustiveStringEnumSchema<DatabaseActivityKind>()([
  "artifact_ready",
  "instance_ready",
  "repository_ready",
  "course_access_granted",
  "assignment_completed",
]);
const fractionPartSchema = z.string().regex(/^(0|[1-9]\d*)$/);
const positiveFractionPartSchema = z.string().regex(/^[1-9]\d*$/);
const eventIdSchema = z.number().int().positive().max(Number.MAX_SAFE_INTEGER);
const activityPageSizeSchema = z.number().int().min(1).max(100);
const activityBaseSchema = {
  event_id: eventIdSchema,
  offering_key: courseOfferingKeySchema,
  course_definition_key: courseDefinitionKeySchema,
  occurred_at: z.iso.datetime({ offset: true }),
  is_cleared: z.boolean(),
} as const;
const assignmentActivitySchema = z.strictObject({
  ...activityBaseSchema,
  assignment_id: z.uuid(),
  assignment_key: z.string().regex(/^[a-z][a-z0-9_-]{2,127}$/),
  activity_kind: databaseActivityKindSchema.exclude(["repository_ready", "course_access_granted"]),
});
const repositoryActivitySchema = z.strictObject({
  ...activityBaseSchema,
  assignment_id: z.null(),
  assignment_key: z.null(),
  activity_kind: z.literal("repository_ready"),
});
const courseAccessActivitySchema = z.strictObject({
  ...activityBaseSchema,
  assignment_id: z.null(),
  assignment_key: z.null(),
  activity_kind: z.literal("course_access_granted"),
});
const activitySchema = z.discriminatedUnion("activity_kind", [
  assignmentActivitySchema,
  repositoryActivitySchema,
  courseAccessActivitySchema,
]) satisfies z.ZodType<DatabaseActivityRow>;

const workspaceResponseSchema = z
  .strictObject({
    as_of: z.iso.datetime({ offset: true }),
    courses: z.array(
      z.strictObject({
        offering_key: courseOfferingKeySchema,
        course_definition_key: courseDefinitionKeySchema,
        // A rolling offering awaiting its first release follows web content by key.
        course_definition_release_id: courseDefinitionReleaseIdSchema.nullable(),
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
        course_definition_key: courseDefinitionKeySchema,
        title: z.string().trim().min(1).max(240),
        published_at: z.iso.datetime({ offset: true }),
      }),
    ),
    assignments: z
      .array(
        z.strictObject({
          id: z.uuid(),
          offering_key: courseOfferingKeySchema,
          course_definition_key: courseDefinitionKeySchema,
          assignment_key: z.string().regex(/^[a-z][a-z0-9_-]{2,127}$/),
          effective_deadline: z.iso.datetime({ offset: true }).nullable(),
          progress_status: databaseProgressStatusSchema,
        }),
      )
      .optional(),
    // Accept the previous RPC shape while a generated migration is applied.
    agenda: z.array(z.never()).optional(),
    activity: z.array(activitySchema).max(ACTIVITY_PAGE_SIZE),
    // Deploy the accepting web parser before adding pagination metadata to the RPC.
    activity_has_more: z.boolean().optional(),
  })
  .refine((response) => (response.assignments === undefined) !== (response.agenda === undefined), {
    message: "Learning workspace must contain either assignments or the legacy agenda.",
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
  readonly courseDefinitionKey: CourseDefinitionKey;
  readonly title: string;
  readonly publishedAt: string;
}

export interface LearningAssignmentSnapshot {
  readonly id: string;
  readonly offeringKey: CourseOfferingKey;
  readonly courseDefinitionKey: CourseDefinitionKey;
  readonly assignmentKey: string;
  readonly effectiveDeadline: string | null;
  readonly status: CourseStatus;
}

interface LearningActivitySnapshotBase {
  readonly eventId: number;
  readonly offeringKey: CourseOfferingKey;
  readonly courseDefinitionKey: CourseDefinitionKey;
  readonly occurredAt: string;
  readonly isCleared: boolean;
}

export type LearningActivitySnapshot = LearningActivitySnapshotBase &
  (
    | {
        readonly assignmentId: string;
        readonly assignmentKey: string;
        readonly kind: Exclude<DatabaseActivityKind, "repository_ready" | "course_access_granted">;
      }
    | {
        readonly assignmentId: null;
        readonly assignmentKey: null;
        readonly kind: Extract<DatabaseActivityKind, "repository_ready">;
      }
    | {
        readonly assignmentId: null;
        readonly assignmentKey: null;
        readonly kind: Extract<DatabaseActivityKind, "course_access_granted">;
      }
  );

export interface LearningSnapshot {
  readonly asOf: string;
  readonly courseOfferings: readonly CourseOfferingSnapshot[];
  readonly assignments: readonly LearningAssignmentSnapshot[];
  readonly announcements: readonly LearningAnnouncementSnapshot[];
  readonly activity: readonly LearningActivitySnapshot[];
  readonly activityHasMore?: boolean;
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

function activitySnapshot(row: z.output<typeof activitySchema>): LearningActivitySnapshot {
  const base = {
    eventId: row.event_id,
    offeringKey: row.offering_key,
    courseDefinitionKey: row.course_definition_key,
    occurredAt: row.occurred_at,
    isCleared: row.is_cleared,
  };

  if (row.activity_kind === "repository_ready" || row.activity_kind === "course_access_granted") {
    return {
      ...base,
      assignmentId: null,
      assignmentKey: null,
      kind: row.activity_kind,
    };
  }

  return {
    ...base,
    assignmentId: row.assignment_id,
    assignmentKey: row.assignment_key,
    kind: row.activity_kind,
  };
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
      courseDefinitionKey: announcement.course_definition_key,
      title: announcement.title,
      publishedAt: announcement.published_at,
    })),
    assignments: (result.assignments ?? []).map((assignment) => ({
      id: assignment.id,
      offeringKey: assignment.offering_key,
      courseDefinitionKey: assignment.course_definition_key,
      assignmentKey: assignment.assignment_key,
      effectiveDeadline: assignment.effective_deadline,
      status: courseStatus(assignment.progress_status),
    })),
    activity: result.activity.map(activitySnapshot),
    ...(result.activity_has_more === undefined
      ? {}
      : { activityHasMore: result.activity_has_more }),
  };
}

export async function loadLearningSnapshot(
  supabase: SupabaseClient<Database>,
): Promise<LearningSnapshot> {
  const { data, error } = await supabase.rpc("get_my_learning_workspace");
  if (error) throwRpcError("Unable to load the learning workspace.", error);
  return parseLearningSnapshot(data);
}

export async function loadParticipantActivity(
  supabase: SupabaseClient<Database>,
  beforeEventId: number | null = null,
  limit = ACTIVITY_PAGE_SIZE,
): Promise<LearningActivitySnapshot[]> {
  const cursor = beforeEventId === null ? null : eventIdSchema.parse(beforeEventId);
  const pageSize = activityPageSizeSchema.parse(limit);
  const { data, error } = await supabase.rpc("list_my_activity", {
    ...(cursor === null ? {} : { p_before_event_id: cursor }),
    p_limit: pageSize,
  });
  if (error) throwRpcError("Unable to load learner activity.", error);
  return z.array(activitySchema).parse(data).map(activitySnapshot);
}

/** Reuse the initial workspace page; retain the old query until its metadata is deployed. */
export async function loadParticipantActivityPage(
  supabase: SupabaseClient<Database>,
  snapshot: Pick<LearningSnapshot, "activity" | "activityHasMore">,
  beforeEventId: number | null,
): Promise<{ activity: readonly LearningActivitySnapshot[]; hasMore: boolean }> {
  if (beforeEventId === null && snapshot.activityHasMore !== undefined) {
    return { activity: snapshot.activity, hasMore: snapshot.activityHasMore };
  }
  const activity = await loadParticipantActivity(supabase, beforeEventId, ACTIVITY_PAGE_SIZE + 1);
  return {
    activity: activity.slice(0, ACTIVITY_PAGE_SIZE),
    hasMore: activity.length > ACTIVITY_PAGE_SIZE,
  };
}

export async function clearParticipantActivity(
  supabase: SupabaseClient<Database>,
  throughEventId: number,
): Promise<number> {
  const eventId = eventIdSchema.parse(throughEventId);
  const { data, error } = await supabase.rpc("clear_my_activity", {
    p_through_event_id: eventId,
  });
  if (error) throwRpcError("Unable to clear learner activity.", error);
  return eventIdSchema.parse(data);
}
