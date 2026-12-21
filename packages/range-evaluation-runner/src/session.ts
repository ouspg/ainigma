import { spawn } from "node:child_process";
import { Socket } from "node:net";
import { fileURLToPath } from "node:url";
import { z } from "zod";
import { runAcp } from "./acp.ts";
import { executionPolicy } from "./execution-policy.ts";
import { frames, readFrame, sendFrame } from "./frames.ts";
import { usageSchema } from "./lifecycle.ts";
import type { ModelProvider } from "./model.ts";

// Single-turn ACP transport. The model and the child never receive the run key.
// The runner approves the prompt before releasing it to the provider.
export async function runSession(
  entry: URL,
  task: string,
  approved: string,
  provider: ModelProvider,
  parent: AbortSignal,
) {
  parent.throwIfAborted();
  const stop = new AbortController();
  const signal = AbortSignal.any([
    parent,
    stop.signal,
    AbortSignal.timeout(executionPolicy.single_decision_session_seconds * 1_000),
  ]);
  const child = spawn(process.execPath, [fileURLToPath(entry)], {
    env: {},
    stdio: ["pipe", "pipe", "ignore", "pipe", "pipe"],
  });
  const closed = new Promise<number | null>((resolve) => {
    child.once("error", () => stop.abort());
    child.once("close", resolve);
  });
  let grace: NodeJS.Timeout | undefined;
  const kill = () => {
    grace = setTimeout(() => child.kill("SIGKILL"), 500);
  };
  signal.addEventListener("abort", kill, { once: true });
  let inference: Promise<z.output<typeof usageSchema>> | undefined;
  try {
    const channel = child.stdio[4];
    if (!(channel instanceof Socket)) throw new Error("Missing inference pipe");
    const requests = frames(channel);
    async function infer(pipe: Socket) {
      const { prompt } = z
        .strictObject({ prompt: z.literal(approved) })
        .parse(await readFrame(requests));
      const response = await provider.infer(prompt, signal);
      const usage = usageSchema.parse(response.usage);
      const text = z.string().max(4096).parse(response.text);
      await sendFrame(pipe, text, signal);
      return usage;
    }
    inference = infer(channel);
    const [result, usage] = await Promise.all([runAcp(child, task, signal), inference]);
    if ((await closed) !== 0 || !(await requests.next()).done)
      throw new Error("Unexpected harness output");
    signal.throwIfAborted();
    return { result, usage };
  } finally {
    signal.removeEventListener("abort", kill);
    stop.abort();
    if (!grace && child.exitCode === null && child.signalCode === null) kill();
    await Promise.allSettled([closed, inference]);
    clearTimeout(grace);
  }
}
