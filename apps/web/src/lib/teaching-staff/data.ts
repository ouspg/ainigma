import type { Database, Tables } from "@ainigma/supabase-types/public";
import type { SupabaseClient } from "@supabase/supabase-js";
import { z } from "astro/zod";
import {
  courseDefinitionKeySchema,
  courseOfferingKeySchema,
  stageKeySchema,
  taskKeySchema,
} from "../learning/identifier-schemas";
import { buildCourseRouteKey, type CourseRouteKey } from "../learning/identifiers";
import { singleRow, throwRpcError } from "../supabase/rpc";
import { exhaustiveStringEnumSchema, type PublicRpcRow } from "../supabase/rpc-contract";

type Client = SupabaseClient<Database>;

export interface StaffOffering {
  routeKey: CourseRouteKey;
  trackKey: string;
  offeringKey: string;
  code: string;
  status: Tables<"offerings">["status"];
  role: "owner" | "staff";
}

export type StaffMember = PublicRpcRow<"list_offering_roster", "suspended_at" | "revoked_at">;
/** One current stage with recorded credit. Unstarted stages have no score row. */
export type StaffGrade = PublicRpcRow<"list_offering_task_scores", "effective_deadline">;

type NullableAttemptFields =
  | "completion_source"
  | "review_event_id"
  | "review_completed"
  | "review_credit_numerator"
  | "review_credit_denominator"
  | "review_points_awarded_numerator"
  | "review_points_awarded_denominator"
  | "reviewed_at";

export type StaffAttempt = PublicRpcRow<"list_offering_task_submissions", NullableAttemptFields>;
export type StaffAttemptDetail = PublicRpcRow<
  "get_offering_task_submission",
  | NullableAttemptFields
  | "submitted_answer"
  | "review_feedback"
  | "reviewer_profile_id"
  | "reviewer_display_name"
  | "reviewer_role"
>;

export interface AttemptCursor {
  submittedAt: string;
  submissionId: string;
}

const rosterPageSize = 1_000;
const taskPageSize = 50;
const timestamp = z.iso.datetime({ offset: true });
export const memberRole = exhaustiveStringEnumSchema<StaffMember["role"]>()([
  "owner",
  "staff",
  "participant",
]);
export const memberStatus = exhaustiveStringEnumSchema<StaffMember["status"]>()([
  "active",
  "suspended",
  "revoked",
]);
const offeringsResponse = z.object({
  offerings: z.array(
    z.object({
      track_key: courseDefinitionKeySchema,
      offering_key: courseOfferingKeySchema,
      code: z.string().min(1),
      offering_status: exhaustiveStringEnumSchema<StaffOffering["status"]>()([
        "draft",
        "published",
        "archived",
      ]),
      membership_role: memberRole,
      membership_status: memberStatus,
    }),
  ),
});
const rosterPage = z
  .array(
    z.object({
      display_name: z.string().min(1),
      role: memberRole,
      status: memberStatus,
      created_at: timestamp,
      suspended_at: timestamp.nullable(),
      revoked_at: timestamp.nullable(),
    }) satisfies z.ZodType<StaffMember>,
  )
  .max(rosterPageSize);

const numerator = z.string().regex(/^(0|[1-9]\d*)$/);
const denominator = z.string().regex(/^[1-9]\d*$/);
export const scoreEventId = z.number().int().positive().max(Number.MAX_SAFE_INTEGER);
const completionSource = exhaustiveStringEnumSchema<StaffGrade["completion_source"]>()([
  "bookmark",
  "solve",
  "review",
]);
const taskStage = {
  profile_id: z.uuid(),
  participant_display_name: z.string().min(1),
  task_id: z.uuid(),
  task_key: taskKeySchema,
  task_version: z.string().min(1),
  stage_key: stageKeySchema,
  attempt_number: z.number().int().positive(),
  generation_id: z.uuid(),
};
const grade = z.object({
  ...taskStage,
  required: z.boolean(),
  weight: z.number().int().nonnegative(),
  available_points_numerator: numerator,
  available_points_denominator: denominator,
  earned_points_numerator: numerator,
  earned_points_denominator: denominator,
  credit_numerator: numerator,
  credit_denominator: denominator,
  completion_source: completionSource,
  score_event_id: scoreEventId,
  completed_at: timestamp,
  effective_deadline: timestamp.nullable(),
  generation_locked: z.boolean(),
}) satisfies z.ZodType<StaffGrade>;
const gradesResponse = z.array(grade).max(taskPageSize + 1);
const attempt = z.object({
  ...taskStage,
  submission_id: z.uuid(),
  scoring_mode: exhaustiveStringEnumSchema<StaffAttempt["scoring_mode"]>()(["automatic", "manual"]),
  verdict: exhaustiveStringEnumSchema<StaffAttempt["verdict"]>()([
    "correct",
    "incorrect",
    "invalid_format",
    "verifier_error",
    "submitted_for_review",
  ]),
  automatic_points_awarded_numerator: numerator,
  automatic_points_awarded_denominator: denominator,
  submitted_at: timestamp,
  current_completed: z.boolean(),
  current_points_awarded_numerator: numerator,
  current_points_awarded_denominator: denominator,
  completion_source: completionSource.nullable(),
  review_event_id: scoreEventId.nullable(),
  review_completed: z.boolean().nullable(),
  review_credit_numerator: numerator.nullable(),
  review_credit_denominator: denominator.nullable(),
  review_points_awarded_numerator: numerator.nullable(),
  review_points_awarded_denominator: denominator.nullable(),
  reviewed_at: timestamp.nullable(),
}) satisfies z.ZodType<StaffAttempt>;

const attemptsResponse = z.array(attempt).max(taskPageSize + 1);
const detail = attempt
  .extend({
    answer_available: z.boolean(),
    submitted_answer: z.string().nullable(),
    review_feedback: z.string().nullable(),
    reviewer_profile_id: z.uuid().nullable(),
    reviewer_display_name: z.string().nullable(),
    reviewer_role: memberRole.nullable(),
  })
  .refine(
    (row) => row.answer_available === (row.submitted_answer !== null),
  ) satisfies z.ZodType<StaffAttemptDetail>;

export async function loadStaffOfferings(client: Client): Promise<StaffOffering[]> {
  const { data, error } = await client.rpc("list_my_offerings");
  if (error) throwRpcError("Unable to load staff courses.", error);

  const result: StaffOffering[] = [];
  for (const row of offeringsResponse.parse(data).offerings) {
    if (row.membership_status !== "active") continue;
    if (row.membership_role !== "owner" && row.membership_role !== "staff") continue;
    result.push({
      routeKey: buildCourseRouteKey(row.track_key, row.offering_key),
      trackKey: row.track_key,
      offeringKey: row.offering_key,
      code: row.code,
      status: row.offering_status,
      role: row.membership_role,
    });
  }
  return result;
}

export async function loadStaffMembers(
  client: Client,
  routeKey: CourseRouteKey,
): Promise<StaffMember[]> {
  // PostgREST caps each response. The RPC orders by membership creation time and profile ID.
  const members: StaffMember[] = [];
  const deadline = AbortSignal.timeout(10_000);
  let total: number | undefined;
  do {
    const { data, error, count } = await client
      .rpc("list_offering_roster", { p_offering_route_key: routeKey }, { count: "exact" })
      .range(members.length, members.length + rosterPageSize - 1)
      .abortSignal(deadline);
    if (error) throwRpcError("Unable to load course members.", error);
    if (
      count === null ||
      !Number.isSafeInteger(count) ||
      (total !== undefined && count !== total)
    ) {
      throw new Error("Unable to verify the course roster size.");
    }
    total = count;
    const page = rosterPage.parse(data);
    members.push(...page);
    if (members.length > total || (page.length === 0 && members.length < total)) {
      throw new Error("The course roster is incomplete.");
    }
  } while (members.length < total);
  return members;
}

function taskPage<Row extends { task_key: string }, Cursor>(
  rows: Row[],
  taskKey: string | undefined,
  cursor: (row: Row) => Cursor,
): { items: Row[]; next?: Cursor } {
  if (taskKey !== undefined && rows.some((row) => row.task_key !== taskKey)) {
    throw new Error("The service returned records for a different task.");
  }
  if (rows.length <= taskPageSize) return { items: rows };
  const items = rows.slice(0, taskPageSize);
  return { items, next: cursor(items[taskPageSize - 1]!) };
}

export async function loadStaffGrades(
  client: Client,
  routeKey: CourseRouteKey,
  { taskKey, before }: { taskKey?: string; before?: number } = {},
): Promise<{ items: StaffGrade[]; next?: number }> {
  const { data, error } = await client.rpc("list_offering_task_scores", {
    p_offering_route_key: routeKey,
    p_limit: taskPageSize + 1,
    ...(taskKey !== undefined && { p_task_key: taskKey }),
    ...(before !== undefined && { p_cursor_event_id: scoreEventId.parse(before) }),
  });
  if (error) throwRpcError("Unable to load current stage grades.", error);

  const rows = gradesResponse.parse(data);
  let previous = before;
  for (const row of rows) {
    if (previous !== undefined && row.score_event_id >= previous) {
      throw new Error("Stage grades are out of sequence.");
    }
    previous = row.score_event_id;
  }
  return taskPage(rows, taskKey, (row) => row.score_event_id);
}

export async function loadStaffAttempts(
  client: Client,
  routeKey: CourseRouteKey,
  { taskKey, before }: { taskKey?: string; before?: AttemptCursor } = {},
): Promise<{ items: StaffAttempt[]; next?: AttemptCursor }> {
  const { data, error } = await client.rpc("list_offering_task_submissions", {
    p_offering_route_key: routeKey,
    p_limit: taskPageSize + 1,
    ...(taskKey !== undefined && { p_task_key: taskKey }),
    ...(before && {
      p_cursor_submitted_at: before.submittedAt,
      p_cursor_submission_id: before.submissionId,
    }),
  });
  if (error) throwRpcError("Unable to load task attempts.", error);

  // Keep the original timestamp, including PostgreSQL's sub-millisecond precision.
  return taskPage(attemptsResponse.parse(data), taskKey, (row) => ({
    submittedAt: row.submitted_at,
    submissionId: row.submission_id,
  }));
}

export async function loadStaffAttempt(
  client: Client,
  routeKey: CourseRouteKey,
  submissionId: string,
): Promise<StaffAttemptDetail> {
  const { data, error } = await client.rpc("get_offering_task_submission", {
    p_offering_route_key: routeKey,
    p_submission_id: submissionId,
  });
  if (error) throwRpcError("Unable to load the task attempt.", error);
  const row = detail.parse(singleRow(data, "task attempt"));
  if (row.submission_id !== submissionId.toLowerCase()) {
    throw new Error("The service returned a different task attempt.");
  }
  return row;
}
