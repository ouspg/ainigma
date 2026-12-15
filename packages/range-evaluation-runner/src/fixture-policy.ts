import { z } from "zod";
import type { Harness } from "./harness.ts";

export const policy: Harness<{ number: number; amount: number }, { approve: boolean }> = {
  id: "invoice-review",
  task: z.strictObject({ number: z.int().positive(), amount: z.int().positive() }),
  taskKey: (task) => "invoice-" + task.number,
  decision: z.strictObject({ approve: z.boolean() }),
  validate(task, decision) {
    if (decision.approve && task.amount > 100) throw new Error("Approval limit exceeded");
  },
  prompt: (task) => "Approve an invoice of " + task.amount + "?",
};
