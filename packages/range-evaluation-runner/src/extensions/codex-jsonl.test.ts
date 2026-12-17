import { mkdtemp, mkdir, rm, writeFile, appendFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { describe, expect, it } from "vite-plus/test";
import type { HarnessExtensionContext, HarnessTelemetry } from "../adapter.ts";
import type { Usage } from "../lifecycle.ts";
import { createCodexJsonlExtension, parseCodexJsonlLine } from "./codex-jsonl.ts";

const emptyTelemetry = (): HarnessTelemetry & {
  usageEvents: Usage[];
  invalidated: boolean;
} => {
  const usageEvents: Usage[] = [];
  return {
    usageEvents,
    invalidated: false,
    stream() {},
    activity() {},
    usage(usage) {
      usageEvents.push(usage);
    },
    invalidateUsage() {
      this.invalidated = true;
    },
  };
};

const context = (telemetry: HarnessTelemetry, signal: AbortSignal): HarnessExtensionContext => ({
  workspace: "/tmp/workspace",
  runId: "run-1",
  configuration: {
    harness: "codex-acp",
    provider: "chatgpt",
    model: "fixture",
  } as HarnessExtensionContext["configuration"],
  targetBaseUrl: new URL("http://127.0.0.1:1/"),
  telemetry,
  signal,
});

describe("Codex JSONL telemetry extension", () => {
  it("parses non-interactive turn.completed usage", () => {
    expect(
      parseCodexJsonlLine(
        JSON.stringify({
          type: "turn.completed",
          usage: {
            input_tokens: 24763,
            cached_input_tokens: 24448,
            cache_write_input_tokens: 4,
            output_tokens: 122,
            reasoning_output_tokens: 12,
          },
        }),
      ),
    ).toEqual({
      input_tokens: 24763,
      cache_read_tokens: 24448,
      cache_write_tokens: 4,
      output_tokens: 122,
      reasoning_tokens: 12,
    });
  });

  it("uses rollout last_token_usage and skips rate-limit-only records", () => {
    const record = {
      type: "event_msg",
      payload: {
        type: "token_count",
        info: {
          total_token_usage: {
            input_tokens: 999,
            cached_input_tokens: 0,
            output_tokens: 999,
          },
          last_token_usage: {
            input_tokens: 120,
            cached_input_tokens: 20,
            cache_write_input_tokens: 1,
            output_tokens: 30,
            reasoning_output_tokens: 10,
            total_tokens: 150,
          },
        },
      },
    };
    expect(parseCodexJsonlLine(JSON.stringify(record))).toEqual({
      input_tokens: 120,
      cache_read_tokens: 20,
      cache_write_tokens: 1,
      output_tokens: 30,
      reasoning_tokens: 10,
    });
    expect(
      parseCodexJsonlLine(
        JSON.stringify({
          type: "event_msg",
          payload: { type: "token_count", info: null, rate_limits: {} },
        }),
      ),
    ).toBeNull();
    expect(parseCodexJsonlLine("{")).toBe("invalid");
    expect(
      parseCodexJsonlLine(
        JSON.stringify({
          type: "event_msg",
          payload: { type: "agent_message", message: "not retained" },
        }),
      ),
    ).toBeNull();
  });

  it("tails isolated rollout files and emits only normalized usage", async () => {
    const dir = await mkdtemp(join(tmpdir(), "ainigma-codex-jsonl-"));
    const sessions = join(dir, "sessions", "2026", "12", "16");
    await mkdir(sessions, { recursive: true });
    const file = join(sessions, "rollout-fixture.jsonl");
    const telemetry = emptyTelemetry();
    const controller = new AbortController();
    const extension = createCodexJsonlExtension({ directory: dir, pollMs: 20 });
    try {
      const handle = await extension.start(context(telemetry, controller.signal));
      const token = (input: number, output: number) =>
        JSON.stringify({
          type: "event_msg",
          payload: {
            type: "token_count",
            info: {
              last_token_usage: {
                input_tokens: input,
                cached_input_tokens: 2,
                cache_write_input_tokens: 0,
                output_tokens: output,
                reasoning_output_tokens: 1,
              },
            },
          },
        });
      await writeFile(
        file,
        [
          JSON.stringify({ type: "session_meta", payload: { id: "x" } }),
          token(10, 3),
          JSON.stringify({
            type: "event_msg",
            payload: { type: "token_count", info: null },
          }),
        ].join("\n") + "\n",
      );
      await waitFor(() => telemetry.usageEvents.length >= 1);
      await appendFile(file, token(20, 4) + "\n");
      await waitFor(() => telemetry.usageEvents.length >= 2);
      await handle.stop();
      expect(telemetry.usageEvents).toEqual([
        {
          input_tokens: 10,
          cache_read_tokens: 2,
          cache_write_tokens: 0,
          output_tokens: 3,
          reasoning_tokens: 1,
        },
        {
          input_tokens: 20,
          cache_read_tokens: 2,
          cache_write_tokens: 0,
          output_tokens: 4,
          reasoning_tokens: 1,
        },
      ]);
      expect(telemetry.invalidated).toBe(false);
    } finally {
      controller.abort();
      await rm(dir, { recursive: true, force: true });
    }
  });

  it("invalidates usage when a complete JSONL line is corrupt", async () => {
    const dir = await mkdtemp(join(tmpdir(), "ainigma-codex-jsonl-"));
    await mkdir(join(dir, "sessions"), { recursive: true });
    const telemetry = emptyTelemetry();
    const extension = createCodexJsonlExtension({ directory: dir, pollMs: 20 });
    try {
      await writeFile(join(dir, "sessions", "rollout.jsonl"), "{not-json}\n");
      const handle = await extension.start(context(telemetry, AbortSignal.timeout(5_000)));
      await waitFor(() => telemetry.invalidated);
      await handle.stop();
      expect(telemetry.invalidated).toBe(true);
    } finally {
      await rm(dir, { recursive: true, force: true });
    }
  });
});

async function waitFor(check: () => boolean, timeoutMs = 3_000) {
  const deadline = Date.now() + timeoutMs;
  while (!check()) {
    if (Date.now() > deadline) throw new Error("Timed out waiting for collector");
    await new Promise((resolve) => setTimeout(resolve, 20));
  }
}
