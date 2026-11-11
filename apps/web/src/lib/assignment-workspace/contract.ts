import { z } from "astro/zod";
import type { Database } from "@ainigma/supabase-types/public";
import { assignmentKeySchema, subpartKeySchema } from "../learning/identifier-schemas";
import { exhaustiveStringEnumSchema } from "../supabase/rpc-contract";
import { assignmentProgressSchema } from "../progress/assignment-progress-contract";

const utf8 = new TextEncoder();
const idempotencyKeySchema = z.string().regex(/^\S{8,128}$/);
const answerSchema = z
  .string()
  .max(65_536)
  .refine((value) => utf8.encode(value).byteLength <= 65_536, "Answer exceeds 65536 bytes");

type AssignmentWorkspaceState = Database["public"]["Enums"]["assignment_workspace_state"];
type ChallengeInstanceState =
  Database["public"]["Functions"]["get_my_challenge_connection_status"]["Returns"][number]["instance_state"];
type AssignmentVerdict =
  Database["public"]["Functions"]["submit_assignment_answer"]["Returns"][number]["verdict"];

export const assignmentWorkspaceStateSchema =
  exhaustiveStringEnumSchema<AssignmentWorkspaceState>()([
    "not_started",
    "building",
    "waiting_for_capacity",
    "provisioning",
    "ready",
    "stopping",
    "stopped",
    "failed",
  ]);

export const assignmentWorkspaceStatusSchema = z.object({
  assignmentId: z.uuid(),
  assignmentKey: assignmentKeySchema,
  assignmentVersion: z.string().min(1),
  hasInstance: z.boolean(),
  state: assignmentWorkspaceStateSchema,
  generationId: z.uuid().nullable(),
  instanceId: z.uuid().nullable(),
  requestedAt: z.string().nullable(),
  failureCode: z.string().min(1).nullable(),
  supportReference: z.string().min(1).nullable(),
});

export const challengeInstanceStateSchema = exhaustiveStringEnumSchema<ChallengeInstanceState>()([
  "provisioning",
  "ready",
  "cleanup_pending",
  "stopped",
]);

export const challengeConnectionStatusSchema = z.object({
  assignmentId: z.uuid(),
  assignmentKey: assignmentKeySchema,
  instanceState: challengeInstanceStateSchema,
  connectionHost: z.string().min(1).nullable(),
  connectionPort: z.number().int().min(1).max(65_535).nullable(),
  challengeEnabled: z.boolean(),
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

export const challengeTicketSchema = z.object({
  ticket: z.string().regex(/^ain1_[A-Za-z0-9_-]{43}$/),
  generation: z.number().int().positive(),
  createdAt: z.string(),
  rotatedAt: z.string().nullable(),
});

export const assignmentOutputKeySchema = z.string().regex(/^[a-z][a-z0-9_-]{0,63}$/);

function isSafeAssignmentDownloadName(value: string): boolean {
  for (const character of value) {
    const codePoint = character.codePointAt(0);
    if (codePoint !== undefined && (codePoint <= 0x1f || codePoint === 0x7f)) return false;
  }
  return !value.includes("/") && !value.includes("\\");
}

export const assignmentDownloadNameSchema = z
  .string()
  .min(1)
  .refine(
    (value) =>
      new TextEncoder().encode(value).length <= 255 &&
      value.trim() === value &&
      value !== "." &&
      value !== ".." &&
      isSafeAssignmentDownloadName(value),
  );
export const assignmentDownloadMediaTypeSchema = z
  .string()
  .min(3)
  .max(255)
  .regex(/^[A-Za-z0-9][A-Za-z0-9!#$%&'*+.^_`|~-]*\/[A-Za-z0-9][A-Za-z0-9!#$%&'*+.^_`|~-]*$/);
export const assignmentDownloadDigestSchema = z.string().regex(/^[0-9a-f]{64}$/);

export const assignmentDownloadSchema = z.object({
  outputId: z.uuid(),
  outputKey: assignmentOutputKeySchema,
  downloadName: assignmentDownloadNameSchema,
  mediaType: assignmentDownloadMediaTypeSchema,
  digest: assignmentDownloadDigestSchema,
  sizeBytes: z.number().int().nonnegative(),
  href: z.string().startsWith("/"),
});

export const assignmentWorkspaceResponseSchema = z.object({
  workspace: assignmentWorkspaceStatusSchema,
  progress: assignmentProgressSchema.pick({
    status: true,
    effectiveDeadline: true,
    generationLocked: true,
  }),
  downloads: z.array(assignmentDownloadSchema),
  answers: z.array(z.object({ subpartKey: subpartKeySchema, completed: z.boolean() })),
  connection: challengeConnectionStatusSchema.nullable(),
});

export const assignmentWorkspaceAnswerResponseSchema = z.object({
  subpartKey: subpartKeySchema,
  generationId: z.uuid(),
  verdict: exhaustiveStringEnumSchema<AssignmentVerdict>()([
    "correct",
    "incorrect",
    "invalid_format",
    "verifier_error",
    "submitted_for_review",
  ]),
});

export const challengeTicketResponseSchema = z.object({ ticket: challengeTicketSchema });

export const assignmentWorkspaceMutationSchema = z.discriminatedUnion("action", [
  z.object({
    action: z.literal("start"),
    assignmentKey: assignmentKeySchema,
    idempotencyKey: idempotencyKeySchema,
  }),
  z.object({
    action: z.literal("stop"),
    assignmentKey: assignmentKeySchema,
    instanceId: z.uuid(),
    idempotencyKey: idempotencyKeySchema,
  }),
  z.object({
    action: z.literal("restart"),
    assignmentKey: assignmentKeySchema,
    instanceId: z.uuid(),
    idempotencyKey: idempotencyKeySchema,
  }),
  z.object({
    action: z.literal("submit_answer"),
    assignmentKey: assignmentKeySchema,
    subpartKey: subpartKeySchema,
    value: answerSchema,
    idempotencyKey: idempotencyKeySchema,
  }),
  z.object({ action: z.literal("reveal"), assignmentKey: assignmentKeySchema }),
  z.object({
    action: z.literal("rotate"),
    assignmentKey: assignmentKeySchema,
    expectedGeneration: z.number().int().positive(),
  }),
]);

export type AssignmentWorkspaceStatus = z.infer<typeof assignmentWorkspaceStatusSchema>;
export type AssignmentDownload = z.infer<typeof assignmentDownloadSchema>;
export type ChallengeConnectionStatus = z.infer<typeof challengeConnectionStatusSchema>;
export type AssignmentWorkspaceResponse = z.infer<typeof assignmentWorkspaceResponseSchema>;
export type AssignmentWorkspaceAnswerResponse = z.infer<
  typeof assignmentWorkspaceAnswerResponseSchema
>;
export type ChallengeTicket = z.infer<typeof challengeTicketSchema>;
