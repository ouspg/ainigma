import { z } from "zod";
import type { HarnessProbeContext } from "./adapter.ts";
import { spawnHarness, type PodmanHarnessSpec } from "./podman.ts";

export interface ProbeLauncher {
  readonly command: string;
  readonly args: readonly string[];
  readonly env?: NodeJS.ProcessEnv;
  readonly cwd?: string;
  /** Optional Podman execution specification used by containerized harness runs. */
  readonly podman?: PodmanHarnessSpec;
}

export interface ProbeOptions {
  readonly timeoutMs?: number;
  readonly context?: HarnessProbeContext;
  /** Adapter-specific capability check after the ACP v2 handshake. */
  readonly validate?: (result: AcpProbeResult) => boolean;
}

export interface AcpProbeResult {
  readonly protocolVersion: 2;
  readonly capabilities?: Record<string, unknown> | undefined;
}

const response = z.object({
  jsonrpc: z.literal("2.0"),
  id: z.literal(1),
  result: z
    .object({
      protocolVersion: z.literal(2),
      capabilities: z.record(z.string(), z.unknown()).optional(),
    })
    .passthrough(),
});

/**
 * Verify that a configured harness really speaks ACP v2. The base protocol
 * check is harness-agnostic; adapters may supply a capability validator. This
 * performs the initialization handshake only; it never sends a task or prompt.
 */
export async function probeHarness(
  launcher: ProbeLauncher,
  options: number | ProbeOptions = 5_000,
): Promise<boolean> {
  const timeoutMs = typeof options === "number" ? options : (options.timeoutMs ?? 5_000);
  const validate = typeof options === "number" ? undefined : options.validate;
  const context = typeof options === "number" ? undefined : options.context;
  const child = spawnHarness(
    launcher,
    context ?? { workspace: process.cwd(), signal: AbortSignal.timeout(timeoutMs) },
  );
  const done = new Promise<void>((resolve) => {
    child.once("close", () => resolve());
    child.once("error", () => resolve());
  });
  let timer: NodeJS.Timeout | undefined;
  try {
    const ok = await new Promise<boolean>((resolve) => {
      let settled = false;
      let bytes = 0;
      let pending = "";
      const finish = (value: boolean) => {
        if (settled) return;
        settled = true;
        resolve(value);
      };
      timer = setTimeout(() => finish(false), timeoutMs);
      child.once("error", () => finish(false));
      child.once("close", () => finish(false));
      if (!child.stdin || !child.stdout) {
        finish(false);
        return;
      }
      child.stdin.once("error", () => finish(false));
      child.stdout.setEncoding("utf8");
      child.stdout.on("data", (chunk: unknown) => {
        if (typeof chunk !== "string") return finish(false);
        bytes += Buffer.byteLength(chunk);
        if (bytes > 64 * 1024) return finish(false);
        pending += chunk;
        for (;;) {
          const end = pending.indexOf("\n");
          if (end < 0) return;
          const line = pending.slice(0, end);
          pending = pending.slice(end + 1);
          let value: unknown;
          try {
            value = JSON.parse(line);
          } catch {
            return finish(false);
          }
          const parsed = response.safeParse(value);
          if (parsed.success) {
            const result = parsed.data.result;
            let accepted = true;
            if (validate) {
              try {
                accepted = validate({
                  protocolVersion: result.protocolVersion,
                  ...(result.capabilities === undefined
                    ? {}
                    : { capabilities: result.capabilities }),
                });
              } catch {
                accepted = false;
              }
            }
            return finish(accepted);
          }
          if (value && typeof value === "object" && "id" in value) return finish(false);
        }
      });
      child.stdin.write(
        JSON.stringify({
          jsonrpc: "2.0",
          id: 1,
          method: "initialize",
          params: { protocolVersion: 2, info: { name: "ainigma-runner-probe", version: "1" } },
        }) + "\n",
      );
    });
    return ok;
  } finally {
    clearTimeout(timer);
    child.kill("SIGKILL");
    await child.removeContainer?.();
    await done;
  }
}
