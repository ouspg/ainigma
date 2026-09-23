import { z } from "astro/zod";

const utf8 = new TextEncoder();
const assignmentKeySchema = z.string().regex(/^[a-z][a-z0-9_-]{2,127}$/);
const subpartKeySchema = z.string().regex(/^[a-z][a-z0-9_-]{0,63}$/);
const idempotencyKeySchema = z.string().regex(/^\S{8,128}$/);
const answerSchema = z
  .string()
  .max(65_536)
  .refine((value) => utf8.encode(value).byteLength <= 65_536, "Answer exceeds 65536 bytes");

export const challengeSubmissionSchema = z.discriminatedUnion("type", [
  z.object({
    type: z.literal("flag"),
    assignmentKey: assignmentKeySchema,
    value: answerSchema,
    idempotencyKey: idempotencyKeySchema,
  }),
  z.object({
    type: z.literal("step"),
    assignmentKey: assignmentKeySchema,
    stepId: subpartKeySchema,
    value: answerSchema,
    idempotencyKey: idempotencyKeySchema,
  }),
  z.object({
    type: z.literal("bookmark"),
    assignmentKey: assignmentKeySchema,
    stepId: subpartKeySchema,
    idempotencyKey: idempotencyKeySchema,
  }),
]);

export { answerSchema, assignmentKeySchema, idempotencyKeySchema, subpartKeySchema };
export type ChallengeSubmission = z.infer<typeof challengeSubmissionSchema>;
