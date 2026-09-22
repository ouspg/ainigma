import { z } from "astro/zod";
import type { SupabaseClient } from "@supabase/supabase-js";
import type { Database } from "@ainigma/supabase-types/public";
import { exhaustiveStringEnumSchema, type PublicRpcRow } from "../supabase/rpc-contract";
import { AssignmentRpcError } from "../progress/assignment-progress";
import {
  assignmentLabStateSchema,
  type AssignmentLabStatus,
  type ChallengeConnectionStatus,
  type ChallengeTicket,
} from "./contract";

type StatusRow = PublicRpcRow<"get_my_challenge_connection_status">;
type VmState = StatusRow["vm_state"];
type LabStatusRow = PublicRpcRow<"get_my_assignment_lab_status">;
type NullableLabColumn =
  | "failure_code"
  | "generation_id"
  | "instance_id"
  | "requested_at"
  | "support_reference";
type LearnerLabStatusRow = Omit<LabStatusRow, NullableLabColumn> & {
  [Key in NullableLabColumn]: LabStatusRow[Key] | null;
};
type GenerationRow = PublicRpcRow<"request_assignment_generation">;

const vmStateSchema = exhaustiveStringEnumSchema<VmState>()([
  "provisioning",
  "ready",
  "cleanup_pending",
  "stopped",
]);
const labStatusRowsSchema: z.ZodType<LearnerLabStatusRow[]> = z.array(
  z.object({
    assignment_id: z.uuid(),
    assignment_key: z.string().min(1),
    assignment_version: z.string().min(1),
    lab_state: assignmentLabStateSchema,
    generation_id: z.uuid().nullable(),
    instance_id: z.uuid().nullable(),
    requested_at: z.string().nullable(),
    failure_code: z.string().min(1).nullable(),
    support_reference: z.string().min(1).nullable(),
  }),
);

const generationRowsSchema: z.ZodType<
  Pick<GenerationRow, "assignment_id" | "assignment_version" | "backend" | "generation_id">[]
> = z.array(
  z.object({
    assignment_id: z.uuid(),
    assignment_version: z.string().min(1),
    backend: z.literal("vm"),
    generation_id: z.uuid(),
  }),
);

const statusRowsSchema = z.array(
  z.object({
    assignment_id: z.uuid(),
    assignment_key: z.string().min(1),
    vm_state: vmStateSchema,
    connection_host: z.string().min(1).nullable(),
    connection_port: z.number().int().min(1).max(65_535).nullable(),
    challenge_enabled: z.boolean(),
    max_concurrent_sessions: z.number().int().positive(),
    remaining_admissions: z.number().int().nonnegative(),
    retry_at: z.string().nullable(),
    session_duration_seconds: z.number().int().positive(),
    idle_timeout_seconds: z.number().int().positive(),
    max_input_bytes: z.number().int().nonnegative(),
    max_output_bytes: z.number().int().nonnegative(),
    last_outcome: z.string().nullable(),
    last_outcome_at: z.string().nullable(),
  }),
);

const ticketRowsSchema = z.array(
  z.object({
    ticket: z.string().regex(/^ain1_[A-Za-z0-9_-]{43}$/),
    generation: z.number().int().positive(),
    created_at: z.string(),
    rotated_at: z.string().nullable(),
  }),
);

function throwRpcError(error: { code: string; message: string }): never {
  throw new AssignmentRpcError(error.code, error.message, error);
}

function ticketFromRows(rows: z.infer<typeof ticketRowsSchema>): ChallengeTicket {
  const row = rows[0];
  if (!row || rows.length !== 1) {
    throw new Error("The challenge service returned an invalid ticket result.");
  }
  return {
    ticket: row.ticket,
    generation: row.generation,
    createdAt: row.created_at,
    rotatedAt: row.rotated_at,
  };
}

export async function loadAssignmentLabStatus(
  supabase: SupabaseClient<Database>,
  assignmentId: string,
): Promise<AssignmentLabStatus> {
  const { data, error } = await supabase.rpc("get_my_assignment_lab_status", {
    p_assignment_id: assignmentId,
  });
  if (error) throwRpcError(error);
  const rows = labStatusRowsSchema.parse(data);
  const row = rows[0];
  if (!row || rows.length !== 1) {
    throw new Error("The lab service returned an invalid lifecycle result.");
  }
  return {
    assignmentId: row.assignment_id,
    assignmentKey: row.assignment_key,
    assignmentVersion: row.assignment_version,
    state: row.lab_state,
    generationId: row.generation_id,
    instanceId: row.instance_id,
    requestedAt: row.requested_at,
    failureCode: row.failure_code,
    supportReference: row.support_reference,
  };
}

export async function requestAssignmentLab(
  supabase: SupabaseClient<Database>,
  assignmentId: string,
  assignmentVersion: string,
  idempotencyKey: string,
): Promise<void> {
  const { data, error } = await supabase.rpc("request_assignment_generation", {
    p_assignment_id: assignmentId,
    p_assignment_version: assignmentVersion,
    p_idempotency_key: idempotencyKey,
  });
  if (error) throwRpcError(error);
  const rows = generationRowsSchema.parse(data);
  const row = rows[0];
  if (
    !row ||
    rows.length !== 1 ||
    row.assignment_id !== assignmentId ||
    row.assignment_version !== assignmentVersion
  ) {
    throw new Error("The lab service returned an invalid generation result.");
  }
}

export async function loadChallengeConnectionStatus(
  supabase: SupabaseClient<Database>,
  assignmentId: string,
): Promise<ChallengeConnectionStatus | null> {
  const { data, error } = await supabase.rpc("get_my_challenge_connection_status");
  if (error) throwRpcError(error);
  const rows = statusRowsSchema.parse(data);
  const matches = rows.filter((row) => row.assignment_id === assignmentId);
  if (matches.length > 1) {
    throw new Error("The challenge service returned duplicate assignment status rows.");
  }
  const row = matches[0];
  return row
    ? {
        assignmentId: row.assignment_id,
        assignmentKey: row.assignment_key,
        vmState: row.vm_state,
        connectionHost: row.connection_host,
        connectionPort: row.connection_port,
        challengeEnabled: row.challenge_enabled,
        maxConcurrentSessions: row.max_concurrent_sessions,
        remainingAdmissions: row.remaining_admissions,
        retryAt: row.retry_at,
        sessionDurationSeconds: row.session_duration_seconds,
        idleTimeoutSeconds: row.idle_timeout_seconds,
        maxInputBytes: row.max_input_bytes,
        maxOutputBytes: row.max_output_bytes,
        lastOutcome: row.last_outcome,
        lastOutcomeAt: row.last_outcome_at,
      }
    : null;
}

export async function revealChallengeTicket(
  supabase: SupabaseClient<Database>,
): Promise<ChallengeTicket> {
  const { data, error } = await supabase.rpc("get_my_challenge_ticket");
  if (error) throwRpcError(error);
  return ticketFromRows(ticketRowsSchema.parse(data));
}

export async function rotateChallengeTicket(
  supabase: SupabaseClient<Database>,
  expectedGeneration: number,
): Promise<ChallengeTicket> {
  const { data, error } = await supabase.rpc("rotate_my_challenge_ticket", {
    p_expected_generation: expectedGeneration,
  });
  if (error) throwRpcError(error);
  return ticketFromRows(ticketRowsSchema.parse(data));
}
