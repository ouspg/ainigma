import { z } from "zod";
import { executionPolicy } from "./execution-policy.ts";
import { instanceSchema, usageSchema } from "./lifecycle.ts";

export const identifier = z.string().regex(/^[a-z][a-z0-9_-]{2,127}$/);
export const inference = z.strictObject({
  type: z.literal("inference"),
  instance: instanceSchema,
  task: z.unknown(),
});
export const answer = z.strictObject({
  text: z.string().min(1).max(4096),
  usage: usageSchema,
});

const count = z.int().nonnegative();
export const maxTargetRequests = executionPolicy.single_decision_max_requests;
export const activity = z
  .array(
    z.strictObject({
      method: z.enum(["GET", "POST"]),
      status: z.int().min(200).max(299),
      sent: count,
      received: count,
      duration_ms: count,
    }),
  )
  .max(maxTargetRequests);
export type Activity = Readonly<z.infer<typeof activity>[number]>;

// Each single-turn runner can submit at most one candidate for API scoring.
export const solved = {
  status: z.literal("solved"),
  points: z.uint32().positive(),
  attempts: z.literal(1),
};
export const unsolved = {
  status: z.literal("unsolved"),
  points: z.literal(0),
  attempts: z.literal([0, 1]),
};
export const runId = z.uuid().lowercase();
const result = { type: z.literal("result"), run_id: runId, activity };
export const report = z.discriminatedUnion("status", [
  z.strictObject({ ...result, ...solved }),
  z.strictObject({ ...result, ...unsolved }),
]);
