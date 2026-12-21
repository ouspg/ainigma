import { executionPolicy } from "./execution-policy.ts";
import { frames, readFrame, sendFrame } from "./frames.ts";
import { runHarness, type Harness } from "./harness.ts";
import { assignmentSchema, evaluate } from "./lifecycle.ts";
import { answer, type Activity } from "./protocol.ts";
import { targetHttp, type TargetHttp } from "./target.ts";

export interface TargetAdapter<Task, Decision> {
  read(target: TargetHttp): Promise<unknown>;
  complete(
    target: TargetHttp,
    task: Task,
    decision: Decision,
  ): Promise<{ kind: "candidate"; answer: string } | { kind: "unsolved" }>;
}

// The caller launches this CLI inside the same isolated network as the test participant.
// Only the assignment pipe carries a key. The harness gets a validated public task.
export async function run<Task, Decision>(
  harness: Harness<Task, Decision>,
  entry: URL,
  adapter: TargetAdapter<Task, Decision>,
) {
  const stop = new AbortController();
  const cancel = () => stop.abort();
  process.once("SIGTERM", cancel);
  process.once("SIGINT", cancel);
  const overall = AbortSignal.any([
    stop.signal,
    AbortSignal.timeout(executionPolicy.single_decision_runner_seconds * 1_000),
  ]);
  const input = frames(process.stdin);
  const disconnect = () => {
    process.stdin.destroy();
  };
  overall.addEventListener("abort", disconnect, { once: true });
  const activity: Activity[] = [];
  let phase = "assignment";
  try {
    await sendFrame(process.stdout, { type: "ready", harness: harness.id }, overall);
    const assignment = assignmentSchema.parse(await readFrame(input));
    phase = "lifecycle";
    const result = await evaluate(
      assignment,
      async (target) => {
        phase = "read";
        const gateway = targetHttp(target, (event) => activity.push(event));
        const task = harness.task.parse(await adapter.read(gateway));
        phase = "session";
        const { decision, usage } = await runHarness(
          harness,
          entry,
          target.instance,
          task,
          {
            id: "delegated",
            async infer(_approvedPrompt, signal) {
              phase = "inference";
              // The host independently rebuilds the approved prompt from this data.
              await sendFrame(
                process.stdout,
                { type: "inference", instance: target.instance, task },
                signal,
              );
              signal.addEventListener("abort", disconnect, { once: true });
              try {
                signal.throwIfAborted();
                const response = answer.parse(await readFrame(input));
                phase = "decision";
                return response;
              } finally {
                signal.removeEventListener("abort", disconnect);
              }
            },
          },
          target.signal,
        );
        phase = "complete";
        const outcome = await adapter.complete(gateway, task, decision);
        phase = "score";
        return { ...outcome, usage };
      },
      overall,
    );
    await sendFrame(process.stdout, { type: "result", ...result, activity }, overall);
  } catch {
    // Errors can contain a response body or credentials, so send only a fixed phase.
    process.stderr.write("Evaluation stopped during " + phase + "\n");
    process.exitCode = 1;
  } finally {
    overall.removeEventListener("abort", disconnect);
    process.stdin.destroy();
    process.off("SIGTERM", cancel);
    process.off("SIGINT", cancel);
  }
}
