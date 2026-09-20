import { z } from "astro/zod";
import { assignmentKeySchema } from "../challenges/submission";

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
  status: challengeConnectionStatusSchema.nullable(),
});

export const challengeTicketResponseSchema = z.object({ ticket: challengeTicketSchema });

export const challengeTicketMutationSchema = z.discriminatedUnion("action", [
  z.object({ action: z.literal("reveal"), assignmentKey: assignmentKeySchema }),
  z.object({
    action: z.literal("rotate"),
    assignmentKey: assignmentKeySchema,
    expectedGeneration: z.number().int().positive(),
  }),
]);

export type ChallengeConnectionStatus = z.infer<typeof challengeConnectionStatusSchema>;
export type ChallengeTicket = z.infer<typeof challengeTicketSchema>;
