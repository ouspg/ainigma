import { z } from "astro/zod";
import type { SupabaseClient } from "@supabase/supabase-js";
import type { Database } from "@ainigma/supabase-types/public";
import { exhaustiveStringEnumSchema, type PublicRpcRow } from "../supabase/rpc-contract";
import { AssignmentRpcError } from "../progress/assignment-progress";
import {
  assignmentDownloadDigestSchema,
  assignmentDownloadMediaTypeSchema,
  assignmentDownloadNameSchema,
  assignmentOutputKeySchema,
  assignmentWorkspaceStateSchema,
  challengeInstanceStateSchema,
  type AssignmentWorkspaceStatus,
  type ChallengeConnectionStatus,
  type ChallengeTicket,
} from "./contract";

type StatusRow = PublicRpcRow<"get_my_challenge_connection_status">;
type NullableStatusColumn =
  | "connection_host"
  | "connection_port"
  | "last_outcome"
  | "last_outcome_at"
  | "retry_at";
type LearnerStatusRow = Omit<StatusRow, NullableStatusColumn> & {
  [Key in NullableStatusColumn]: StatusRow[Key] | null;
};
type WorkspaceStatusRow = PublicRpcRow<"get_my_assignment_workspace_status">;
type NullableWorkspaceColumn =
  | "failure_code"
  | "generation_id"
  | "instance_id"
  | "requested_at"
  | "support_reference";
type LearnerWorkspaceStatusRow = Omit<WorkspaceStatusRow, NullableWorkspaceColumn> & {
  [Key in NullableWorkspaceColumn]: WorkspaceStatusRow[Key] | null;
};
type GenerationRow = PublicRpcRow<"request_assignment_generation">;
type GenerationBackend = Exclude<GenerationRow["backend"], "static">;
type GenerationResultRow = Omit<
  Pick<GenerationRow, "assignment_id" | "assignment_version" | "backend" | "generation_id">,
  "backend"
> & { backend: GenerationBackend };
type OutputRow = PublicRpcRow<"get_my_assignment_outputs">;
type DownloadRow = Pick<
  OutputRow,
  | "download_name"
  | "generation_id"
  | "media_type"
  | "object_digest"
  | "output_id"
  | "output_key"
  | "output_kind"
  | "size_bytes"
>;
type NullableDownloadColumn = "download_name" | "media_type" | "object_digest" | "size_bytes";
type LearnerOutputRow = Omit<DownloadRow, NullableDownloadColumn> & {
  [Key in NullableDownloadColumn]: DownloadRow[Key] | null;
};
type DownloadLocatorRow = PublicRpcRow<"get_my_assignment_download">;

export interface AssignmentDownloadRecord {
  readonly outputId: string;
  readonly outputKey: string;
  readonly downloadName: string;
  readonly mediaType: string;
  readonly digest: string;
  readonly sizeBytes: number;
}

export interface AssignmentDownloadLocator extends AssignmentDownloadRecord {
  readonly objectRef: string;
}

const workspaceStatusRowsSchema: z.ZodType<LearnerWorkspaceStatusRow[]> = z.array(
  z.object({
    assignment_id: z.uuid(),
    assignment_key: z.string().min(1),
    assignment_version: z.string().min(1),
    has_instance: z.boolean(),
    workspace_state: assignmentWorkspaceStateSchema,
    generation_id: z.uuid().nullable(),
    instance_id: z.uuid().nullable(),
    requested_at: z.string().nullable(),
    failure_code: z.string().min(1).nullable(),
    support_reference: z.string().min(1).nullable(),
  }),
);

const generationBackendSchema = exhaustiveStringEnumSchema<GenerationBackend>()([
  "artifact",
  "instance",
]);

const generationRowsSchema: z.ZodType<GenerationResultRow[]> = z.array(
  z.object({
    assignment_id: z.uuid(),
    assignment_version: z.string().min(1),
    backend: generationBackendSchema,
    generation_id: z.uuid(),
  }),
);

const instanceControlRowsSchema = z.array(
  z.object({
    instance_id: z.uuid(),
    control_kind: z.enum(["stop", "restart"]),
    control_status: z.enum(["queued", "claimed", "completed", "cancelled"]),
    successor_generation_id: z.uuid().nullable(),
  }),
);

const downloadRowsSchema: z.ZodType<LearnerOutputRow[]> = z.array(
  z.object({
    generation_id: z.uuid(),
    output_id: z.uuid(),
    output_key: assignmentOutputKeySchema,
    output_kind: z.enum(["download", "instruction_data"]),
    download_name: assignmentDownloadNameSchema.nullable(),
    media_type: assignmentDownloadMediaTypeSchema.nullable(),
    object_digest: assignmentDownloadDigestSchema.nullable(),
    size_bytes: z.number().int().nonnegative().nullable(),
  }),
);

const downloadLocatorRowsSchema: z.ZodType<DownloadLocatorRow[]> = z.array(
  z.object({
    output_id: z.uuid(),
    output_key: assignmentOutputKeySchema,
    download_name: assignmentDownloadNameSchema,
    media_type: assignmentDownloadMediaTypeSchema,
    object_ref: z.string().min(1),
    object_digest: assignmentDownloadDigestSchema,
    size_bytes: z.number().int().nonnegative(),
  }),
);

const statusRowsSchema: z.ZodType<LearnerStatusRow[]> = z.array(
  z.object({
    assignment_id: z.uuid(),
    assignment_key: z.string().min(1),
    instance_state: challengeInstanceStateSchema,
    connection_host: z.string().min(1).nullable(),
    connection_port: z.number().int().min(1).max(65_535).nullable(),
    challenge_enabled: z.boolean(),
    max_concurrent_sessions: z.number().int().positive(),
    remaining_admissions: z.number().int().nonnegative(),
    retry_at: z.string().nullable(),
    bucket_capacity: z.number().int().positive(),
    refill_tokens: z.number().int().positive(),
    refill_period_seconds: z.number().int().positive(),
    rolling_hour_limit: z.number().int().positive(),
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

export async function loadAssignmentWorkspaceStatus(
  supabase: SupabaseClient<Database>,
  assignmentId: string,
): Promise<AssignmentWorkspaceStatus> {
  const { data, error } = await supabase.rpc("get_my_assignment_workspace_status", {
    p_assignment_id: assignmentId,
  });
  if (error) throwRpcError(error);
  const rows = workspaceStatusRowsSchema.parse(data);
  const row = rows[0];
  if (!row || rows.length !== 1) {
    throw new Error("The assignment service returned an invalid workspace lifecycle result.");
  }
  return {
    assignmentId: row.assignment_id,
    assignmentKey: row.assignment_key,
    assignmentVersion: row.assignment_version,
    hasInstance: row.has_instance,
    state: row.workspace_state,
    generationId: row.generation_id,
    instanceId: row.instance_id,
    requestedAt: row.requested_at,
    failureCode: row.failure_code,
    supportReference: row.support_reference,
  };
}

export async function requestAssignmentWorkspace(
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
    throw new Error("The assignment service returned an invalid generation result.");
  }
}

export async function requestAssignmentInstanceControl(
  supabase: SupabaseClient<Database>,
  action: "stop" | "restart",
  instanceId: string,
  idempotencyKey: string,
): Promise<void> {
  const { data, error } = await supabase.rpc(
    action === "stop" ? "request_assignment_instance_stop" : "request_assignment_instance_restart",
    { p_instance_id: instanceId, p_idempotency_key: idempotencyKey },
  );
  if (error) throwRpcError(error);
  const rows = instanceControlRowsSchema.parse(data);
  const row = rows[0];
  if (
    !row ||
    rows.length !== 1 ||
    row.instance_id !== instanceId ||
    row.control_kind !== action ||
    (action === "restart" && row.successor_generation_id === null) ||
    (action === "stop" && row.successor_generation_id !== null)
  ) {
    throw new Error("The assignment service returned an invalid instance control result.");
  }
  if (row.control_status === "cancelled") {
    throw new AssignmentRpcError("PT409", "instance_control_cancelled", row);
  }
}

export async function loadAssignmentDownloads(
  supabase: SupabaseClient<Database>,
  assignmentId: string,
  generationId: string,
): Promise<AssignmentDownloadRecord[]> {
  const { data, error } = await supabase.rpc("get_my_assignment_outputs", {
    p_assignment_id: assignmentId,
  });
  if (error) throwRpcError(error);

  return downloadRowsSchema.parse(data).flatMap((row): AssignmentDownloadRecord[] => {
    if (row.generation_id !== generationId || row.output_kind !== "download") return [];
    if (
      row.download_name === null ||
      row.media_type === null ||
      row.object_digest === null ||
      row.size_bytes === null
    ) {
      throw new Error("The assignment service returned incomplete download metadata.");
    }
    return [
      {
        outputId: row.output_id,
        outputKey: row.output_key,
        downloadName: row.download_name,
        mediaType: row.media_type,
        digest: row.object_digest,
        sizeBytes: row.size_bytes,
      },
    ];
  });
}

export async function resolveAssignmentDownload(
  supabase: SupabaseClient<Database>,
  assignmentId: string,
  outputId: string,
): Promise<AssignmentDownloadLocator> {
  const { data, error } = await supabase.rpc("get_my_assignment_download", {
    p_assignment_id: assignmentId,
    p_output_id: outputId,
  });
  if (error) throwRpcError(error);
  const rows = downloadLocatorRowsSchema.parse(data);
  const row = rows[0];
  if (!row || rows.length !== 1) {
    throw new Error("The assignment service returned an invalid download result.");
  }
  return {
    outputId: row.output_id,
    outputKey: row.output_key,
    downloadName: row.download_name,
    mediaType: row.media_type,
    objectRef: row.object_ref,
    digest: row.object_digest,
    sizeBytes: row.size_bytes,
  };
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
        instanceState: row.instance_state,
        connectionHost: row.connection_host,
        connectionPort: row.connection_port,
        challengeEnabled: row.challenge_enabled,
        maxConcurrentSessions: row.max_concurrent_sessions,
        remainingAdmissions: row.remaining_admissions,
        retryAt: row.retry_at,
        bucketCapacity: row.bucket_capacity,
        refillTokens: row.refill_tokens,
        refillPeriodSeconds: row.refill_period_seconds,
        rollingHourLimit: row.rolling_hour_limit,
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
