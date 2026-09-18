import { z } from "astro/zod";

export const challengeSubmissionSchema = z.discriminatedUnion("type", [
  z.object({
    type: z.literal("flag"),
    taskId: z.string().min(1),
    value: z.string(),
    idempotencyKey: z.string().min(8).max(128),
  }),
  z.object({
    type: z.literal("step"),
    taskId: z.string().min(1),
    stepId: z.string().min(1),
    value: z.string(),
    idempotencyKey: z.string().min(8).max(128),
  }),
  z.object({
    type: z.literal("bookmark"),
    taskId: z.string().min(1),
    stepId: z.string().min(1),
    idempotencyKey: z.string().min(8).max(128),
  }),
]);

export type ChallengeSubmission = z.infer<typeof challengeSubmissionSchema>;
