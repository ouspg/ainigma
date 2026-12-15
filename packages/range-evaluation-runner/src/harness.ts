import type { z } from "zod";
import type { ModelProvider } from "./model.ts";
import { targetUrl, type Target } from "./lifecycle.ts";
import { inference } from "./protocol.ts";
import { serveHarness } from "./serve.ts";
import { runSession } from "./session.ts";

export type { ModelProvider } from "./model.ts";

// Trusted code shared at build time. Only the public task crosses the ACP boundary.
export interface Harness<Task, Decision> {
  readonly id: string;
  readonly task: z.ZodType<Task>;
  readonly decision: z.ZodType<Decision>;
  taskKey(task: Task): string;
  prompt(task: Task): string;
  validate(task: Task, decision: Decision): void;
}

export function publicBrief(instance: Target["instance"], instructions: string) {
  return targetUrl(instance) + "\n" + instructions;
}

function parseDecision<Task, Decision>(harness: Harness<Task, Decision>, task: Task, text: string) {
  const decision = harness.decision.parse(JSON.parse(text));
  harness.validate(task, decision);
  return decision;
}

export async function serve<Task, Decision>(harness: Harness<Task, Decision>) {
  await serveHarness(async (input, model, signal) => {
    const request = inference.parse(JSON.parse(input));
    const task = harness.task.parse(request.task);
    const response = await model.infer(publicBrief(request.instance, harness.prompt(task)), signal);
    signal.throwIfAborted();
    return JSON.stringify(parseDecision(harness, task, response.text));
  });
}

export async function runHarness<Task, Decision>(
  harness: Harness<Task, Decision>,
  entry: URL,
  instance: Target["instance"],
  task: Task,
  provider: ModelProvider,
  parent: AbortSignal,
) {
  const { result, usage } = await runSession(
    entry,
    JSON.stringify({ type: "inference", instance, task }),
    publicBrief(instance, harness.prompt(task)),
    provider,
    parent,
  );
  // Validate again in the runner before a decision can reach the target.
  return { decision: parseDecision(harness, task, result), usage };
}
