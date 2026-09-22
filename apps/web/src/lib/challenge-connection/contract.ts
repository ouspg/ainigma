import { z } from "astro/zod";
import type { Database } from "@ainigma/supabase-types/public";
import { assignmentKeySchema } from "../challenges/submission";
import { exhaustiveStringEnumSchema } from "../supabase/rpc-contract";

type AssignmentLabState = Database["public"]["Enums"]["assignment_lab_state"];

export const assignmentLabStateSchema = exhaustiveStringEnumSchema<AssignmentLabState>()([
  "not_started",
  "building",
  "waiting_for_capacity",
  "provisioning",
  "ready",
  "stopping",
  "stopped",
  "failed",
]);

export const assignmentLabStatusSchema = z.object({
  assignmentId: z.uuid(),
  assignmentKey: z.string().min(1),
  assignmentVersion: z.string().min(1),
  state: assignmentLabStateSchema,
  generationId: z.uuid().nullable(),
  instanceId: z.uuid().nullable(),
  requestedAt: z.string().nullable(),
  failureCode: z.string().min(1).nullable(),
  supportReference: z.string().min(1).nullable(),
});

export const challengeVmStateSchema = z.enum([
  "provisioning",
  "ready",
  "cleanup_pending",
  "stopped",
]);

export const challengeConnectionStatusSchema = z.object({
  assignmentId: z.uuid(),
  assignmentKey: z.string().min(1),
  vmState: challengeVmStateSchema,
  connectionHost: z.string().min(1).nullable(),
  connectionPort: z.number().int().min(1).max(65_535).nullable(),
  challengeEnabled: z.boolean(),
  maxConcurrentSessions: z.number().int().positive(),
  remainingAdmissions: z.number().int().nonnegative(),
  retryAt: z.string().nullable(),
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

export const challengeConnectionResponseSchema = z.object({
  lab: assignmentLabStatusSchema,
  status: challengeConnectionStatusSchema.nullable(),
});

export const challengeTicketResponseSchema = z.object({ ticket: challengeTicketSchema });

export const challengeConnectionMutationSchema = z.discriminatedUnion("action", [
  z.object({
    action: z.literal("start"),
    assignmentKey: assignmentKeySchema,
    idempotencyKey: z.string().regex(/^\S{8,128}$/),
  }),
  z.object({ action: z.literal("reveal"), assignmentKey: assignmentKeySchema }),
  z.object({
    action: z.literal("rotate"),
    assignmentKey: assignmentKeySchema,
    expectedGeneration: z.number().int().positive(),
  }),
]);

export type AssignmentLabStatus = z.infer<typeof assignmentLabStatusSchema>;
export type ChallengeConnectionStatus = z.infer<typeof challengeConnectionStatusSchema>;
export type ChallengeConnectionResponse = z.infer<typeof challengeConnectionResponseSchema>;
export type ChallengeTicket = z.infer<typeof challengeTicketSchema>;
