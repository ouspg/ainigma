import { z } from "astro/zod";
import type { Database } from "@ainigma/supabase-types/public";
import { taskKeySchema, stageKeySchema } from "../learning/identifier-schemas";
import { exhaustiveStringEnumSchema } from "../supabase/rpc-contract";
import { taskProgressSchema } from "../progress/task-progress-contract";

const utf8 = new TextEncoder();
const idempotencyKeySchema = z.string().regex(/^\S{8,128}$/);
const answerSchema = z
  .string()
  .max(65_536)
  .refine((value) => utf8.encode(value).byteLength <= 65_536, "Answer exceeds 65536 bytes");

type TaskWorkspaceState = Database["public"]["Enums"]["task_workspace_state"];
type TaskInstanceState =
  Database["public"]["Functions"]["get_my_ingress_connection_status"]["Returns"][number]["instance_state"];
type TaskVerdict =
  Database["public"]["Functions"]["submit_task_answer"]["Returns"][number]["verdict"];

export const taskWorkspaceStateSchema = exhaustiveStringEnumSchema<TaskWorkspaceState>()([
  "not_started",
  "building",
  "waiting_for_capacity",
  "provisioning",
  "ready",
  "stopping",
  "stopped",
  "failed",
]);

export const taskWorkspaceStatusSchema = z.object({
  taskId: z.uuid(),
  taskKey: taskKeySchema,
  taskVersion: z.string().min(1),
  hasInstance: z.boolean(),
  state: taskWorkspaceStateSchema,
  generationId: z.uuid().nullable(),
  instanceId: z.uuid().nullable(),
  requestedAt: z.string().nullable(),
  failureCode: z.string().min(1).nullable(),
  supportReference: z.string().min(1).nullable(),
});

export const taskInstanceStateSchema = exhaustiveStringEnumSchema<TaskInstanceState>()([
  "provisioning",
  "ready",
  "cleanup_pending",
  "stopped",
]);

export const ingressConnectionStatusSchema = z.object({
  taskId: z.uuid(),
  taskKey: taskKeySchema,
  instanceState: taskInstanceStateSchema,
  connectionHost: z.string().min(1).nullable(),
  connectionPort: z.number().int().min(1).max(65_535).nullable(),
  ingressEnabled: z.boolean(),
  rateLimitEnabled: z.boolean(),
  maxConcurrentSessions: z.number().int().positive(),
  remainingAdmissions: z.number().int().nonnegative(),
  retryAt: z.string().nullable(),
  bucketCapacity: z.number().int().positive(),
  refillTokens: z.number().int().positive(),
  refillPeriodSeconds: z.number().int().positive(),
  rollingHourLimit: z.number().int().positive(),
  sessionDurationSeconds: z.number().int().positive(),
  idleTimeoutSeconds: z.number().int().positive(),
  maxInputBytes: z.number().int().nonnegative(),
  maxOutputBytes: z.number().int().nonnegative(),
  lastOutcome: z.string().nullable(),
  lastOutcomeAt: z.string().nullable(),
});

export const ingressTicketSchema = z.object({
  ticket: z.string().regex(/^ain1_[A-Za-z0-9_-]{43}$/),
  generation: z.number().int().positive(),
  createdAt: z.string(),
  rotatedAt: z.string().nullable(),
});

export const taskOutputKeySchema = z.string().regex(/^[a-z][a-z0-9_-]{0,63}$/);

function isSafeTaskDownloadName(value: string): boolean {
  for (const character of value) {
    const codePoint = character.codePointAt(0);
    if (codePoint !== undefined && (codePoint <= 0x1f || codePoint === 0x7f)) return false;
  }
  return !value.includes("/") && !value.includes("\\");
}

export const taskDownloadNameSchema = z
  .string()
  .min(1)
  .refine(
    (value) =>
      new TextEncoder().encode(value).length <= 255 &&
      value.trim() === value &&
      value !== "." &&
      value !== ".." &&
      isSafeTaskDownloadName(value),
  );
export const taskDownloadMediaTypeSchema = z
  .string()
  .min(3)
  .max(255)
  .regex(/^[A-Za-z0-9][A-Za-z0-9!#$%&'*+.^_`|~-]*\/[A-Za-z0-9][A-Za-z0-9!#$%&'*+.^_`|~-]*$/);
export const taskDownloadDigestSchema = z.string().regex(/^[0-9a-f]{64}$/);

export const taskDownloadSchema = z.object({
  outputId: z.uuid(),
  outputKey: taskOutputKeySchema,
  downloadName: taskDownloadNameSchema,
  mediaType: taskDownloadMediaTypeSchema,
  digest: taskDownloadDigestSchema,
  sizeBytes: z.number().int().nonnegative(),
  href: z.string().startsWith("/"),
});

export const taskWorkspaceResponseSchema = z.object({
  workspace: taskWorkspaceStatusSchema,
  progress: taskProgressSchema.pick({
    status: true,
    effectiveDeadline: true,
    generationLocked: true,
  }),
  downloads: z.array(taskDownloadSchema),
  answers: z.array(z.object({ stageKey: stageKeySchema, completed: z.boolean() })),
  connection: ingressConnectionStatusSchema.nullable(),
});

export const taskWorkspaceAnswerResponseSchema = z.object({
  stageKey: stageKeySchema,
  generationId: z.uuid(),
  verdict: exhaustiveStringEnumSchema<TaskVerdict>()([
    "correct",
    "incorrect",
    "invalid_format",
    "verifier_error",
    "submitted_for_review",
  ]),
});

export const ingressTicketResponseSchema = z.object({ ticket: ingressTicketSchema });

export const taskWorkspaceMutationSchema = z.discriminatedUnion("action", [
  z.object({
    action: z.literal("start"),
    taskKey: taskKeySchema,
    idempotencyKey: idempotencyKeySchema,
  }),
  z.object({
    action: z.literal("stop"),
    taskKey: taskKeySchema,
    instanceId: z.uuid(),
    idempotencyKey: idempotencyKeySchema,
  }),
  z.object({
    action: z.literal("restart"),
    taskKey: taskKeySchema,
    instanceId: z.uuid(),
    idempotencyKey: idempotencyKeySchema,
  }),
  z.object({
    action: z.literal("submit_answer"),
    taskKey: taskKeySchema,
    stageKey: stageKeySchema,
    value: answerSchema,
    idempotencyKey: idempotencyKeySchema,
  }),
  z.object({ action: z.literal("reveal"), taskKey: taskKeySchema }),
  z.object({
    action: z.literal("rotate"),
    taskKey: taskKeySchema,
    expectedGeneration: z.number().int().positive(),
  }),
]);

export type TaskWorkspaceStatus = z.infer<typeof taskWorkspaceStatusSchema>;
export type TaskDownload = z.infer<typeof taskDownloadSchema>;
export type IngressConnectionStatus = z.infer<typeof ingressConnectionStatusSchema>;
export type TaskWorkspaceResponse = z.infer<typeof taskWorkspaceResponseSchema>;
export type TaskWorkspaceAnswerResponse = z.infer<typeof taskWorkspaceAnswerResponseSchema>;
export type IngressTicket = z.infer<typeof ingressTicketSchema>;
