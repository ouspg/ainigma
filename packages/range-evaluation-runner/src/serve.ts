import { Socket } from "node:net";
import { z } from "zod";
import { serveAcp } from "./acp.ts";
import { frames, readFrame, sendFrame } from "./frames.ts";
import type { ModelProvider } from "./model.ts";

// ACP uses stdin and stdout. The result and model channels have their own pipes.
export async function serveHarness(
  execute: (task: string, model: ModelProvider, signal: AbortSignal) => Promise<string>,
) {
  const pipe = new Socket({ fd: 4, readable: true, writable: true });
  const responses = frames(pipe);
  const model: ModelProvider = {
    id: "delegated",
    async infer(prompt, signal) {
      await sendFrame(pipe, { prompt }, signal);
      const cancel = () => pipe.destroy();
      signal.addEventListener("abort", cancel, { once: true });
      try {
        signal.throwIfAborted();
        const text = z
          .string()
          .max(4096)
          .parse(await readFrame(responses));
        return { text, usage: {} };
      } finally {
        signal.removeEventListener("abort", cancel);
      }
    },
  };

  try {
    await serveAcp((task, signal) => execute(task, model, signal));
  } catch {
    process.exitCode = 1;
  } finally {
    pipe.destroy();
  }
}
