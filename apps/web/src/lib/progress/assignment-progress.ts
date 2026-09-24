import { z } from "astro/zod";
import type { SupabaseClient } from "@supabase/supabase-js";
import type { CourseRouteKey } from "../learning/identifiers";
import type { Database } from "@ainigma/supabase-types/public";
import { exhaustiveStringEnumSchema, type PublicRpcRow } from "../supabase/rpc-contract";
import type { AssignmentProgress } from "./assignment-progress-contract";
import { PublicRpcError } from "../supabase/rpc-error";

type AssignmentProgressRow = PublicRpcRow<"get_my_assignment_progress">;
type DatabaseProgressStatus = AssignmentProgressRow["progress_status"];
type AssignmentCompletionSource = AssignmentProgressRow["completion_source"];
type AssignmentSubpartType = AssignmentProgressRow["subpart_type"];
type AssignmentSubmissionRow = PublicRpcRow<"submit_assignment_answer">;

export type AssignmentVerdict = AssignmentSubmissionRow["verdict"];

const assignmentCompletionSourceSchema = exhaustiveStringEnumSchema<AssignmentCompletionSource>()([
  "bookmark",
  "verification",
  "manual_review",
]);
const assignmentSubpartTypeSchema = exhaustiveStringEnumSchema<AssignmentSubpartType>()([
  "learner_answer",
  "shared_answer",
  "bookmark",
]);
const databaseProgressStatusSchema = exhaustiveStringEnumSchema<DatabaseProgressStatus>()([
  "not_started",
  "in_progress",
  "completed",
]);
const assignmentVerdictSchema = exhaustiveStringEnumSchema<AssignmentVerdict>()([
  "correct",
  "incorrect",
  "invalid_format",
  "verifier_error",
  "submitted_for_review",
]);

export interface SubmitAssignmentAnswerInput {
  assignmentId: string;
  answer: string;
  idempotencyKey: string;
  subpartKey: string | null;
}

export interface ExactFraction {
  numerator: string;
  denominator: string;
}

export interface AssignmentSubmissionResult {
  submissionId: string;
  assignmentId: string;
  subpartKey: string;
  verdict: AssignmentVerdict;
  pointsAwarded: ExactFraction;
  attemptNumber: number;
  generationId: string;
  submittedAt: string;
}

const exactFractionComponentSchema = z.string().regex(/^(0|[1-9]\d*)$/);
const exactFractionDenominatorSchema = z.string().regex(/^[1-9]\d*$/);

export interface SetAssignmentBookmarkInput {
  courseRouteKey: CourseRouteKey;
  assignmentKey: string;
  assignmentVersion: string;
  subpartKey: string;
  completed: boolean;
}

export interface AssignmentBookmarkResult {
  offeringKey: string;
  assignmentKey: string;
  assignmentVersion: string;
  subpartKey: string;
  completed: boolean;
  updatedAt: string;
}

const assignmentProgressRowsSchema = z.array(
  z.object({
    assignment_id: z.uuid(),
    assignment_key: z.string().min(1),
    assignment_version: z.string().min(1),
    subpart_key: z.string().min(1),
    subpart_type: assignmentSubpartTypeSchema,
    required: z.boolean(),
    weight: z.number().int().nonnegative(),
    available_points_numerator: exactFractionComponentSchema,
    available_points_denominator: exactFractionDenominatorSchema,
    earned_points_numerator: exactFractionComponentSchema,
    earned_points_denominator: exactFractionDenominatorSchema,
    completed: z.boolean(),
    completion_source: assignmentCompletionSourceSchema.nullable(),
    bookmarked: z.boolean(),
    effective_deadline: z.iso.datetime({ offset: true }).nullable(),
    generation_locked: z.boolean(),
    progress_status: databaseProgressStatusSchema,
    required_subparts_completed: z.number().int().nonnegative(),
    required_subparts_total: z.number().int().nonnegative(),
    earned_points_total_numerator: exactFractionComponentSchema,
    earned_points_total_denominator: exactFractionDenominatorSchema,
    available_points_total_numerator: exactFractionComponentSchema,
    available_points_total_denominator: exactFractionDenominatorSchema,
    required_progress_percent: z.number().int().nonnegative().nullable(),
  }),
);

const assignmentSubmissionRowsSchema = z.array(
  z.object({
    submission_id: z.uuid(),
    assignment_id: z.uuid(),
    subpart_key: z.string().min(1),
    verdict: assignmentVerdictSchema,
    points_awarded_numerator: exactFractionComponentSchema,
    points_awarded_denominator: exactFractionDenominatorSchema,
    attempt_number: z.number().int().positive(),
    generation_id: z.uuid(),
    submitted_at: z.string(),
  }),
);

const assignmentBookmarkRowsSchema = z.array(
  z.object({
    offering_key: z.string().min(1),
    assignment_key: z.string().min(1),
    assignment_version: z.string().min(1),
    subpart_key: z.string().min(1),
    completed: z.boolean(),
    updated_at: z.string(),
  }),
);

export class AssignmentRpcError extends PublicRpcError {
  constructor(rpcCode: string, rpcMessage: string, cause: unknown) {
    super("The assignment service is unavailable.", rpcCode, rpcMessage, cause);
    this.name = "AssignmentRpcError";
  }
}

function throwRpcError(error: { code: string; message: string }): never {
  throw new AssignmentRpcError(error.code, error.message, error);
}

function progressStatus(value: DatabaseProgressStatus): AssignmentProgress["status"] {
  switch (value) {
    case "not_started":
      return "not-started";
    case "in_progress":
      return "in-progress";
    case "completed":
      return "completed";
  }
}

function firstRow<T>(rows: T[], description: string): T {
  const first = rows[0];
  if (!first) throw new Error(`The assignment service returned no ${description}.`);
  return first;
}

export async function loadAssignmentProgress(
  supabase: SupabaseClient<Database>,
  courseRouteKey: CourseRouteKey,
  assignmentKey: string,
): Promise<AssignmentProgress> {
  const { data, error } = await supabase.rpc("get_my_assignment_progress", {
    p_course_route_key: courseRouteKey,
    p_assignment_key: assignmentKey,
  });
  if (error) throwRpcError(error);

  const rows = assignmentProgressRowsSchema.parse(data);
  const first = firstRow(rows, "progress rows");
  if (
    first.assignment_key !== assignmentKey ||
    !rows.every(
      (row) =>
        row.assignment_id === first.assignment_id &&
        row.assignment_key === first.assignment_key &&
        row.assignment_version === first.assignment_version &&
        row.effective_deadline === first.effective_deadline &&
        row.progress_status === first.progress_status &&
        row.generation_locked === first.generation_locked,
    )
  ) {
    throw new Error("The assignment service returned inconsistent progress rows.");
  }

  return {
    assignmentId: first.assignment_id,
    assignmentKey: first.assignment_key,
    assignmentVersion: first.assignment_version,
    completedSteps: rows.filter((row) => row.completed).map((row) => row.subpart_key),
    answerSubparts: rows
      .filter(
        (row) => row.subpart_type === "learner_answer" || row.subpart_type === "shared_answer",
      )
      .map((row) => row.subpart_key),
    effectiveDeadline: first.effective_deadline,
    generationLocked: first.generation_locked,
    status: progressStatus(first.progress_status),
  };
}

export async function submitAssignmentAnswer(
  supabase: SupabaseClient<Database>,
  input: SubmitAssignmentAnswerInput,
): Promise<AssignmentSubmissionResult> {
  const args =
    input.subpartKey === null
      ? {
          p_assignment_id: input.assignmentId,
          p_answer: input.answer,
          p_idempotency_key: input.idempotencyKey,
        }
      : {
          p_assignment_id: input.assignmentId,
          p_answer: input.answer,
          p_idempotency_key: input.idempotencyKey,
          p_subpart_key: input.subpartKey,
        };
  const { data, error } = await supabase.rpc("submit_assignment_answer", args);
  if (error) throwRpcError(error);

  const row = firstRow(assignmentSubmissionRowsSchema.parse(data), "submission rows");
  return {
    submissionId: row.submission_id,
    assignmentId: row.assignment_id,
    subpartKey: row.subpart_key,
    verdict: row.verdict,
    pointsAwarded: {
      numerator: row.points_awarded_numerator,
      denominator: row.points_awarded_denominator,
    },
    attemptNumber: row.attempt_number,
    generationId: row.generation_id,
    submittedAt: row.submitted_at,
  };
}

export async function setAssignmentBookmark(
  supabase: SupabaseClient<Database>,
  input: SetAssignmentBookmarkInput,
): Promise<AssignmentBookmarkResult> {
  const { data, error } = await supabase.rpc("set_my_assignment_bookmark", {
    p_course_route_key: input.courseRouteKey,
    p_assignment_key: input.assignmentKey,
    p_assignment_version: input.assignmentVersion,
    p_subpart_key: input.subpartKey,
    p_completed: input.completed,
  });
  if (error) throwRpcError(error);

  const row = firstRow(assignmentBookmarkRowsSchema.parse(data), "bookmark rows");
  return {
    offeringKey: row.offering_key,
    assignmentKey: row.assignment_key,
    assignmentVersion: row.assignment_version,
    subpartKey: row.subpart_key,
    completed: row.completed,
    updatedAt: row.updated_at,
  };
}
