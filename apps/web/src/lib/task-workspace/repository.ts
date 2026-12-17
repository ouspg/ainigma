import { z } from "astro/zod";
import type { SupabaseClient } from "@supabase/supabase-js";
import type { Database } from "@ainigma/supabase-types/public";
import { exhaustiveStringEnumSchema, type PublicRpcRow } from "../supabase/rpc-contract";
import { PublicRpcError, singleRow, throwRpcError } from "../supabase/rpc";
import {
  taskDownloadDigestSchema,
  taskDownloadMediaTypeSchema,
  taskDownloadNameSchema,
  taskOutputKeySchema,
  taskWorkspaceStateSchema,
  taskInstanceStateSchema,
  type TaskWorkspaceStatus,
  type IngressConnectionStatus,
  type IngressTicket,
} from "./contract";

type ParticipantStatusRow = PublicRpcRow<
  "get_my_ingress_connection_status",
  "connection_host" | "connection_port" | "last_outcome" | "last_outcome_at" | "retry_at"
>;
type ParticipantWorkspaceStatusRow = PublicRpcRow<
  "get_my_task_workspace_status",
  "failure_code" | "generation_id" | "instance_id" | "requested_at" | "support_reference"
>;
type GenerationRow = PublicRpcRow<"request_task_generation">;
type GenerationBackend = Exclude<GenerationRow["backend"], "static">;
type GenerationResultRow = Pick<GenerationRow, "task_id" | "task_version" | "generation_id"> & {
  backend: GenerationBackend;
};
type ParticipantOutputRow = Pick<
  PublicRpcRow<
    "get_my_task_outputs",
    "download_name" | "media_type" | "object_digest" | "size_bytes"
  >,
  | "download_name"
  | "generation_id"
  | "media_type"
  | "object_digest"
  | "output_id"
  | "output_key"
  | "output_kind"
  | "size_bytes"
>;
type DownloadLocatorRow = PublicRpcRow<"get_my_task_download">;
type InstanceControlRow = Pick<
  PublicRpcRow<"request_task_instance_stop", "successor_generation_id"> &
    PublicRpcRow<"request_task_instance_restart", "successor_generation_id">,
  "instance_id" | "control_kind" | "control_status" | "successor_generation_id"
>;

export interface TaskDownloadRecord {
  readonly outputId: string;
  readonly outputKey: string;
  readonly downloadName: string;
  readonly mediaType: string;
  readonly digest: string;
  readonly sizeBytes: number;
}

export interface TaskDownloadLocator extends TaskDownloadRecord {
  readonly objectRef: string;
}

const workspaceStatusRowsSchema: z.ZodType<ParticipantWorkspaceStatusRow[]> = z.array(
  z.object({
    task_id: z.uuid(),
    task_key: z.string().min(1),
    task_version: z.string().min(1),
    has_instance: z.boolean(),
    workspace_state: taskWorkspaceStateSchema,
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
    task_id: z.uuid(),
    task_version: z.string().min(1),
    backend: generationBackendSchema,
    generation_id: z.uuid(),
  }),
);

const instanceControlRowsSchema: z.ZodType<InstanceControlRow[]> = z.array(
  z.object({
    instance_id: z.uuid(),
    control_kind: exhaustiveStringEnumSchema<InstanceControlRow["control_kind"]>()([
      "stop",
      "restart",
    ]),
    control_status: exhaustiveStringEnumSchema<InstanceControlRow["control_status"]>()([
      "queued",
      "claimed",
      "completed",
      "cancelled",
    ]),
    successor_generation_id: z.uuid().nullable(),
  }),
);

const downloadRowsSchema: z.ZodType<ParticipantOutputRow[]> = z.array(
  z.object({
    generation_id: z.uuid(),
    output_id: z.uuid(),
    output_key: taskOutputKeySchema,
    output_kind: z.enum(["download", "instruction_data"]),
    download_name: taskDownloadNameSchema.nullable(),
    media_type: taskDownloadMediaTypeSchema.nullable(),
    object_digest: taskDownloadDigestSchema.nullable(),
    size_bytes: z.number().int().nonnegative().nullable(),
  }),
);

const downloadLocatorRowsSchema: z.ZodType<DownloadLocatorRow[]> = z.array(
  z.object({
    output_id: z.uuid(),
    output_key: taskOutputKeySchema,
    download_name: taskDownloadNameSchema,
    media_type: taskDownloadMediaTypeSchema,
    object_ref: z.string().min(1),
    object_digest: taskDownloadDigestSchema,
    size_bytes: z.number().int().nonnegative(),
  }),
);

const statusRowsSchema: z.ZodType<ParticipantStatusRow[]> = z.array(
  z.object({
    task_id: z.uuid(),
    task_key: z.string().min(1),
    instance_state: taskInstanceStateSchema,
    connection_host: z.string().min(1).nullable(),
    connection_port: z.number().int().min(1).max(65_535).nullable(),
    ingress_enabled: z.boolean(),
    rate_limit_enabled: z.boolean(),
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

function ticketFromRows(rows: z.infer<typeof ticketRowsSchema>): IngressTicket {
  const row = singleRow(rows, "ticket results");
  return {
    ticket: row.ticket,
    generation: row.generation,
    createdAt: row.created_at,
    rotatedAt: row.rotated_at,
  };
}

export async function loadTaskWorkspaceStatus(
  supabase: SupabaseClient<Database>,
  taskId: string,
): Promise<TaskWorkspaceStatus> {
  const { data, error } = await supabase.rpc("get_my_task_workspace_status", {
    p_task_id: taskId,
  });
  if (error) throwRpcError("The assignment service is unavailable.", error);
  const rows = workspaceStatusRowsSchema.parse(data);
  const row = singleRow(rows, "workspace lifecycle results");
  return {
    taskId: row.task_id,
    taskKey: row.task_key,
    taskVersion: row.task_version,
    hasInstance: row.has_instance,
    state: row.workspace_state,
    generationId: row.generation_id,
    instanceId: row.instance_id,
    requestedAt: row.requested_at,
    failureCode: row.failure_code,
    supportReference: row.support_reference,
  };
}

export async function requestTaskWorkspace(
  supabase: SupabaseClient<Database>,
  taskId: string,
  taskVersion: string,
  idempotencyKey: string,
): Promise<void> {
  const { data, error } = await supabase.rpc("request_task_generation", {
    p_task_id: taskId,
    p_task_version: taskVersion,
    p_idempotency_key: idempotencyKey,
  });
  if (error) throwRpcError("The assignment service is unavailable.", error);
  const rows = generationRowsSchema.parse(data);
  const row = rows[0];
  if (!row || rows.length !== 1 || row.task_id !== taskId || row.task_version !== taskVersion) {
    throw new Error("The assignment service returned an invalid generation result.");
  }
}

export async function requestTaskInstanceControl(
  supabase: SupabaseClient<Database>,
  action: "stop" | "restart",
  instanceId: string,
  idempotencyKey: string,
): Promise<void> {
  const { data, error } = await supabase.rpc(
    action === "stop" ? "request_task_instance_stop" : "request_task_instance_restart",
    { p_instance_id: instanceId, p_idempotency_key: idempotencyKey },
  );
  if (error) throwRpcError("The assignment service is unavailable.", error);
  const rows = instanceControlRowsSchema.parse(data);
  const row = singleRow(rows, "instance control results");
  if (
    row.instance_id !== instanceId ||
    row.control_kind !== action ||
    (action === "restart" && row.successor_generation_id === null) ||
    (action === "stop" && row.successor_generation_id !== null)
  ) {
    throw new Error("The assignment service returned an invalid instance control result.");
  }
  if (row.control_status === "cancelled") {
    throw new PublicRpcError(
      "The assignment service is unavailable.",
      "PT409",
      "instance_control_cancelled",
      row,
    );
  }
}

export async function loadTaskDownloads(
  supabase: SupabaseClient<Database>,
  taskId: string,
  generationId: string,
): Promise<TaskDownloadRecord[]> {
  const { data, error } = await supabase.rpc("get_my_task_outputs", {
    p_task_id: taskId,
  });
  if (error) throwRpcError("The assignment service is unavailable.", error);

  return downloadRowsSchema.parse(data).flatMap((row): TaskDownloadRecord[] => {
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

export async function resolveTaskDownload(
  supabase: SupabaseClient<Database>,
  taskId: string,
  outputId: string,
): Promise<TaskDownloadLocator> {
  const { data, error } = await supabase.rpc("get_my_task_download", {
    p_task_id: taskId,
    p_output_id: outputId,
  });
  if (error) throwRpcError("The assignment service is unavailable.", error);
  const rows = downloadLocatorRowsSchema.parse(data);
  const row = singleRow(rows, "download results");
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

export async function loadIngressConnectionStatus(
  supabase: SupabaseClient<Database>,
  taskId: string,
): Promise<IngressConnectionStatus | null> {
  const { data, error } = await supabase.rpc("get_my_ingress_connection_status");
  if (error) throwRpcError("The assignment service is unavailable.", error);
  const rows = statusRowsSchema.parse(data);
  const matches = rows.filter((row) => row.task_id === taskId);
  if (matches.length > 1) {
    throw new Error("The challenge service returned duplicate assignment status rows.");
  }
  const row = matches[0];
  return row
    ? {
        taskId: row.task_id,
        taskKey: row.task_key,
        instanceState: row.instance_state,
        connectionHost: row.connection_host,
        connectionPort: row.connection_port,
        ingressEnabled: row.ingress_enabled,
        rateLimitEnabled: row.rate_limit_enabled,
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

export async function revealIngressTicket(
  supabase: SupabaseClient<Database>,
): Promise<IngressTicket> {
  const { data, error } = await supabase.rpc("get_my_ingress_ticket");
  if (error) throwRpcError("The assignment service is unavailable.", error);
  return ticketFromRows(ticketRowsSchema.parse(data));
}

export async function rotateIngressTicket(
  supabase: SupabaseClient<Database>,
  expectedGeneration: number,
): Promise<IngressTicket> {
  const { data, error } = await supabase.rpc("rotate_my_ingress_ticket", {
    p_expected_generation: expectedGeneration,
  });
  if (error) throwRpcError("The assignment service is unavailable.", error);
  return ticketFromRows(ticketRowsSchema.parse(data));
}
