import { z } from "astro/zod";
import type { SupabaseClient } from "@supabase/supabase-js";
import type { CourseRouteKey } from "../learning/identifiers";
import type { Database } from "@ainigma/supabase-types/public";
import { exhaustiveStringEnumSchema, type PublicRpcRow } from "../supabase/rpc-contract";
import type { TaskProgress } from "./task-progress-contract";
import { firstRow, throwRpcError } from "../supabase/rpc";

type TaskProgressRow = PublicRpcRow<"get_my_task_progress">;
type DatabaseProgressStatus = TaskProgressRow["progress_status"];
type TaskCompletionSource = TaskProgressRow["completion_source"];
type TaskStageType = TaskProgressRow["stage_type"];
type TaskSubmissionRow = PublicRpcRow<"submit_task_answer">;

export type TaskVerdict = TaskSubmissionRow["verdict"];

const taskCompletionSourceSchema = exhaustiveStringEnumSchema<TaskCompletionSource>()([
  "bookmark",
  "solve",
  "review",
]);
const taskStageTypeSchema = exhaustiveStringEnumSchema<TaskStageType>()([
  "generated_answer",
  "shared_answer",
  "bookmark",
]);
const databaseProgressStatusSchema = exhaustiveStringEnumSchema<DatabaseProgressStatus>()([
  "not_started",
  "in_progress",
  "completed",
]);
const taskVerdictSchema = exhaustiveStringEnumSchema<TaskVerdict>()([
  "correct",
  "incorrect",
  "invalid_format",
  "verifier_error",
  "submitted_for_review",
]);

export interface SubmitTaskAnswerInput {
  taskId: string;
  answer: string;
  idempotencyKey: string;
  stageKey: string;
}

export interface ExactFraction {
  numerator: string;
  denominator: string;
}

export interface TaskSubmissionResult {
  submissionId: string;
  taskId: string;
  stageKey: string;
  verdict: TaskVerdict;
  pointsAwarded: ExactFraction;
  attemptNumber: number;
  generationId: string;
  submittedAt: string;
}

const exactFractionComponentSchema = z.string().regex(/^(0|[1-9]\d*)$/);
const exactFractionDenominatorSchema = z.string().regex(/^[1-9]\d*$/);

const taskProgressRowsSchema = z.array(
  z.object({
    task_id: z.uuid(),
    task_key: z.string().min(1),
    task_version: z.string().min(1),
    stage_key: z.string().min(1),
    stage_type: taskStageTypeSchema,
    required: z.boolean(),
    weight: z.number().int().nonnegative(),
    available_points_numerator: exactFractionComponentSchema,
    available_points_denominator: exactFractionDenominatorSchema,
    earned_points_numerator: exactFractionComponentSchema,
    earned_points_denominator: exactFractionDenominatorSchema,
    completed: z.boolean(),
    completion_source: taskCompletionSourceSchema.nullable(),
    bookmarked: z.boolean(),
    effective_deadline: z.iso.datetime({ offset: true }).nullable(),
    generation_locked: z.boolean(),
    progress_status: databaseProgressStatusSchema,
    required_stages_completed: z.number().int().nonnegative(),
    required_stages_total: z.number().int().nonnegative(),
    earned_points_total_numerator: exactFractionComponentSchema,
    earned_points_total_denominator: exactFractionDenominatorSchema,
    available_points_total_numerator: exactFractionComponentSchema,
    available_points_total_denominator: exactFractionDenominatorSchema,
    required_progress_percent: z.number().int().nonnegative().nullable(),
  }),
);

const taskSubmissionRowsSchema = z.array(
  z.object({
    submission_id: z.uuid(),
    task_id: z.uuid(),
    stage_key: z.string().min(1),
    verdict: taskVerdictSchema,
    points_awarded_numerator: exactFractionComponentSchema,
    points_awarded_denominator: exactFractionDenominatorSchema,
    attempt_number: z.number().int().positive(),
    generation_id: z.uuid(),
    submitted_at: z.string(),
  }),
);

function progressStatus(value: DatabaseProgressStatus): TaskProgress["status"] {
  switch (value) {
    case "not_started":
      return "not-started";
    case "in_progress":
      return "in-progress";
    case "completed":
      return "completed";
  }
}

export async function loadTaskProgress(
  supabase: SupabaseClient<Database>,
  courseRouteKey: CourseRouteKey,
  taskKey: string,
): Promise<TaskProgress> {
  const { data, error } = await supabase.rpc("get_my_task_progress", {
    p_offering_route_key: courseRouteKey,
    p_task_key: taskKey,
  });
  if (error) throwRpcError("The assignment service is unavailable.", error);

  const rows = taskProgressRowsSchema.parse(data);
  const first = firstRow(rows, "progress rows");
  if (
    first.task_key !== taskKey ||
    !rows.every(
      (row) =>
        row.task_id === first.task_id &&
        row.task_key === first.task_key &&
        row.task_version === first.task_version &&
        row.effective_deadline === first.effective_deadline &&
        row.progress_status === first.progress_status &&
        row.generation_locked === first.generation_locked,
    )
  ) {
    throw new Error("The assignment service returned inconsistent progress rows.");
  }

  return {
    taskId: first.task_id,
    taskKey: first.task_key,
    taskVersion: first.task_version,
    completedSteps: rows.filter((row) => row.completed).map((row) => row.stage_key),
    answerStages: rows
      .filter((row) => row.stage_type === "generated_answer" || row.stage_type === "shared_answer")
      .map((row) => row.stage_key),
    effectiveDeadline: first.effective_deadline,
    generationLocked: first.generation_locked,
    status: progressStatus(first.progress_status),
  };
}

export async function submitTaskAnswer(
  supabase: SupabaseClient<Database>,
  input: SubmitTaskAnswerInput,
): Promise<TaskSubmissionResult> {
  const { data, error } = await supabase.rpc("submit_task_answer", {
    p_task_id: input.taskId,
    p_answer: input.answer,
    p_idempotency_key: input.idempotencyKey,
    p_stage_key: input.stageKey,
  });
  if (error) throwRpcError("The assignment service is unavailable.", error);

  const row = firstRow(taskSubmissionRowsSchema.parse(data), "submission rows");
  return {
    submissionId: row.submission_id,
    taskId: row.task_id,
    stageKey: row.stage_key,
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
