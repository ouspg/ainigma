import { randomUUID } from "node:crypto";
import { mkdtemp, rm } from "node:fs/promises";
import { createServer } from "node:http";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { describe, expect, it } from "vite-plus/test";
import type { HarnessRunContext } from "../adapter.ts";
import { PlanUnavailable } from "../chatgpt.ts";
import { maxThinkingBytes, maxToolCalls } from "../model.ts";
import type { StreamFields } from "../trace.ts";
import { createCustomHarnessAdapter, defaultCustomHarnessLauncher } from "./custom.ts";

async function target() {
  const answer = "flag{" + "c".repeat(64) + "}";
  const server = createServer((request, response) => {
    if (request.method === "GET" && request.url === "/receipt.json") {
      response.writeHead(200, { "content-type": "application/json" });
      response.end(JSON.stringify({ answer }));
      return;
    }
    response.writeHead(404).end();
  });
  await new Promise<void>((resolve) => server.listen(0, "127.0.0.1", resolve));
  const address = server.address();
  if (!address || typeof address === "string") throw new Error("No address");
  return { server, answer, base: `http://127.0.0.1:${address.port}/` };
}

describe("custom harness adapter trace", () => {
  it("only accepts timeout and cancellation details on failed ACP tool updates", async () => {
    const workspace = await mkdtemp(join(tmpdir(), "ainigma-custom-adapter-"));
    const streams: StreamFields[] = [];
    const acp = new URL("../acp.ts", import.meta.url).href;
    const fixture = `
      import { serveAcp } from ${JSON.stringify(acp)};
      await serveAcp(async (_brief, _signal, { client, sessionId }) => {
        const updates = [
          ["timeout", "failed", "timeout"],
          ["cancelled", "failed", "cancelled"],
          ["generic", "failed"],
          ["invalid", "failed", "success"],
          ["completed", "completed", "timeout"],
          ["stopped", "cancelled", "timeout"],
          ["pending", "in_progress", "cancelled"],
          ["pending", "completed"],
        ];
        for (const [toolCallId, status, detail] of updates) {
          await client.notify("session/update", {
            sessionId,
            update: {
              sessionUpdate: "tool_call_update", toolCallId, name: "http", status,
              _meta: { "ainigma.dev/tool-outcome": detail },
            },
          });
        }
        return "done";
      });
    `;
    const adapter = createCustomHarnessAdapter({
      launcher: { command: process.execPath, args: ["--input-type=module", "-e", fixture] },
    });
    const signal = AbortSignal.timeout(10_000);
    const prepared = await adapter.prepare({
      workspace,
      runId: randomUUID(),
      configuration: {
        provider: "compatible-fixture",
        model: "model-a",
        harness: "ainigma-acp-v2",
        tool_calling: "openai_chat",
        repetitions: 1,
        timeout_seconds: 60,
      },
      targetBaseUrl: new URL("http://127.0.0.1/"),
      telemetry: {
        stream(fields) {
          streams.push(fields);
        },
        activity() {},
        usage() {},
        invalidateUsage() {},
      },
      createModelProvider: () => ({
        id: "fixture",
        async infer() {
          throw new Error("Unexpected inference");
        },
      }),
      signal,
    } as HarnessRunContext);
    try {
      expect(await prepared.run("fixture", signal)).toBe("done");
      expect(streams.filter((event) => event.kind === "tool_result")).toMatchObject([
        { tool_call_id: "timeout", outcome: "timeout" },
        { tool_call_id: "cancelled", outcome: "cancelled" },
        { tool_call_id: "generic", outcome: "error" },
        { tool_call_id: "invalid", outcome: "error" },
        { tool_call_id: "completed", outcome: "success" },
        { tool_call_id: "stopped", outcome: "cancelled" },
        { tool_call_id: "pending", outcome: "success" },
      ]);
    } finally {
      await prepared.dispose?.();
      await rm(workspace, { recursive: true, force: true });
    }
  }, 15_000);

  it("records the visible model conversation and tool payloads without redaction", async () => {
    const { server, answer, base } = await target();
    const workspace = await mkdtemp(join(tmpdir(), "ainigma-custom-adapter-"));
    const streams: StreamFields[] = [];
    let calls = 0;
    const flushing = Promise.withResolvers<void>();
    const recovered = Promise.withResolvers<void>();
    const adapter = createCustomHarnessAdapter({ launcher: defaultCustomHarnessLauncher });
    const prepared = await adapter.prepare({
      workspace,
      configuration: {
        provider: "compatible-fixture",
        model: "model-a",
        harness: "ainigma-acp-v2",
        tool_calling: "openai_chat",
        repetitions: 1,
        timeout_seconds: 60,
      },
      runId: randomUUID(),
      targetBaseUrl: new URL(base),
      telemetry: {
        stream(fields) {
          streams.push(fields);
        },
        activity() {},
        async flush() {
          flushing.resolve();
          await recovered.promise;
        },
        usage() {},
        invalidateUsage() {},
      },
      createModelProvider() {
        return {
          id: "fixture",
          async infer() {
            throw new Error("Unexpected prompt inference");
          },
          async chat() {
            calls++;
            return calls === 1
              ? {
                  text: "Inspecting target.",
                  thinking: "Need the receipt first.",
                  tool_calls: [
                    {
                      id: "call-1",
                      name: "http",
                      arguments: { method: "GET", path: "/receipt.json" },
                    },
                  ],
                  usage: {},
                }
              : {
                  text: "",
                  tool_calls: [
                    {
                      id: "call-2",
                      name: "submit_answers",
                      arguments: { answers: { flag: answer } },
                    },
                  ],
                  usage: {},
                };
          },
        };
      },
      signal: AbortSignal.timeout(10_000),
    } as HarnessRunContext);
    const brief = [
      "TASK_KEY=fixture",
      "DEADLINE=2026-12-16T00:00:00Z",
      "STAGES=flag",
      `TARGET_BASE_URL=${base}`,
    ].join("\n");
    try {
      const execution = prepared.run(brief, AbortSignal.timeout(10_000));
      await flushing.promise;
      expect(calls).toBe(0);
      recovered.resolve();
      const payload = await execution;
      expect(JSON.parse(payload)).toEqual({
        kind: "candidate",
        candidates: [{ stage_key: "flag", answer }],
      });
      expect(streams[0]).toMatchObject({
        kind: "system_message",
        text: expect.stringContaining(`Target URL: ${base}`),
      });
      expect(streams[1]).toMatchObject({
        kind: "user_message",
        text: expect.stringContaining("Audit the assigned target"),
      });
      const visible = JSON.stringify(streams);
      for (const hidden of [
        "TASK_KEY=fixture",
        "DEADLINE=",
        "STAGES=flag",
        "TARGET_BASE_URL=",
        "TASK BRIEF",
      ]) {
        expect(visible).not.toContain(hidden);
      }
      expect(visible).toContain(base);
      expect(streams.filter((event) => event.kind === "iteration_start")).toHaveLength(2);
      expect(streams).toEqual(
        expect.arrayContaining([
          expect.objectContaining({
            kind: "assistant_thought",
            iteration: 1,
            text: "Need the receipt first.",
          }),
          expect.objectContaining({
            kind: "assistant_message",
            iteration: 1,
            text: "Inspecting target.",
          }),
          expect.objectContaining({
            kind: "tool_call",
            tool_code: "http",
            tool_name: "http",
            text: expect.stringContaining('"/receipt.json"'),
          }),
          expect.objectContaining({
            kind: "tool_result",
            tool_code: "http",
            tool_name: "http",
            outcome: "success",
            text: expect.stringContaining("HTTP 200"),
          }),
          expect.objectContaining({
            kind: "tool_result",
            tool_code: "http",
            tool_name: "http",
            outcome: "success",
            text: expect.stringContaining(answer),
          }),
          expect.objectContaining({
            kind: "tool_call",
            tool_code: "other",
            tool_name: "submit_answers",
            text: expect.stringContaining(answer),
          }),
        ]),
      );
      expect(JSON.stringify(streams)).toContain(answer);
    } finally {
      await prepared.dispose?.();
      await new Promise<void>((resolve) => server.close(() => resolve()));
      await rm(workspace, { recursive: true, force: true });
    }
  }, 15_000);

  it("reports the harness failure reason and closes the final iteration", async () => {
    const { server, base } = await target();
    const workspace = await mkdtemp(join(tmpdir(), "ainigma-custom-adapter-"));
    const streams: StreamFields[] = [];
    const adapter = createCustomHarnessAdapter({ launcher: defaultCustomHarnessLauncher });
    const prepared = await adapter.prepare({
      workspace,
      configuration: {
        provider: "compatible-fixture",
        model: "model-a",
        harness: "ainigma-acp-v2",
        tool_calling: "openai_chat",
        repetitions: 1,
        timeout_seconds: 60,
      },
      runId: randomUUID(),
      targetBaseUrl: new URL(base),
      telemetry: {
        stream(fields) {
          streams.push(fields);
        },
        activity() {},
        usage() {},
        invalidateUsage() {},
      },
      createModelProvider() {
        return {
          id: "fixture",
          async infer() {
            throw new Error("Unexpected prompt inference");
          },
          async chat() {
            return {
              text: "",
              tool_calls: [
                {
                  id: "call-" + crypto.randomUUID(),
                  name: "http",
                  arguments: { method: "GET", path: "/ready" },
                },
              ],
              usage: {},
            };
          },
        };
      },
      signal: AbortSignal.timeout(10_000),
    } as HarnessRunContext);
    const brief = [
      "TASK_KEY=fixture",
      "DEADLINE=2026-12-16T00:00:00Z",
      "ITERATION_LIMIT=12",
      "STAGES=flag",
      `TARGET_BASE_URL=${base}`,
    ].join("\n");
    try {
      await expect(prepared.run(brief, AbortSignal.timeout(10_000))).rejects.toThrow(
        "Model iteration limit reached (12)",
      );
      expect(streams.at(-1)).toMatchObject({
        kind: "iteration_end",
        iteration: 12,
        outcome: "error",
      });
    } finally {
      await prepared.dispose?.();
      await new Promise<void>((resolve) => server.close(() => resolve()));
      await rm(workspace, { recursive: true, force: true });
    }
  }, 15_000);

  it("retries a confirmed plan outage once and reports a plain error with identical text", async () => {
    const base = "https://fixture.targets.test:55401/";
    const workspace = await mkdtemp(join(tmpdir(), "ainigma-custom-adapter-"));
    const streams: StreamFields[] = [];
    let calls = 0;
    const adapter = createCustomHarnessAdapter({ launcher: defaultCustomHarnessLauncher });
    const prepared = await adapter.prepare({
      workspace,
      configuration: {
        provider: "compatible-fixture",
        model: "model-a",
        harness: "ainigma-acp-v2",
        tool_calling: "openai_chat",
        repetitions: 1,
        timeout_seconds: 60,
      },
      runId: randomUUID(),
      targetBaseUrl: new URL(base),
      telemetry: {
        stream(fields) {
          streams.push(fields);
        },
        activity() {},
        usage() {},
        invalidateUsage() {},
      },
      createModelProvider() {
        return {
          id: "fixture",
          async infer() {
            throw new Error("Unexpected prompt inference");
          },
          async chat() {
            calls++;
            if (calls === 1) throw new PlanUnavailable("ChatGPT plan unavailable");
            throw new Error("ChatGPT plan unavailable");
          },
        };
      },
      signal: AbortSignal.timeout(15_000),
    } as HarnessRunContext);
    const brief = [
      `DEADLINE=${new Date(Date.now() + 60_000).toISOString()}`,
      "STAGES=flag",
      `TARGET_BASE_URL=${base}`,
    ].join("\n");
    try {
      const failure = "Model inference failed: ChatGPT plan unavailable";
      await expect(prepared.run(brief, AbortSignal.timeout(15_000))).rejects.toThrow(failure);
      expect(calls).toBe(2);
      expect(streams.at(-1)).toMatchObject({
        kind: "iteration_end",
        iteration: 1,
        outcome: "error",
        text: failure,
      });
    } finally {
      await prepared.dispose?.();
      await rm(workspace, { recursive: true, force: true });
    }
  }, 20_000);

  it("streams 256 KiB reasoning with NUL bytes and executes 32 tool calls in one turn", async () => {
    const { server, answer, base } = await target();
    const workspace = await mkdtemp(join(tmpdir(), "ainigma-custom-adapter-"));
    const streams: StreamFields[] = [];
    const seenRequests: Array<readonly unknown[]> = [];
    let calls = 0;
    const longThinking = `audit\0payload ${"r".repeat(maxThinkingBytes - 14)}`;
    const expectedThinking = longThinking.replaceAll("\0", "\uFFFD");
    const encryptedItem = { id: "rs_adapter", encrypted_content: "gAAAAABopaque" };
    const adapter = createCustomHarnessAdapter({ launcher: defaultCustomHarnessLauncher });
    const prepared = await adapter.prepare({
      workspace,
      configuration: {
        provider: "compatible-fixture",
        model: "model-a",
        harness: "ainigma-acp-v2",
        tool_calling: "openai_chat",
        repetitions: 1,
        timeout_seconds: 60,
      },
      runId: randomUUID(),
      targetBaseUrl: new URL(base),
      telemetry: {
        stream(fields) {
          streams.push(fields);
        },
        activity() {},
        usage() {},
        invalidateUsage() {},
      },
      createModelProvider() {
        return {
          id: "fixture",
          async infer() {
            throw new Error("Unexpected prompt inference");
          },
          async chat(request) {
            seenRequests.push(request.messages);
            calls++;
            return calls === 1
              ? {
                  text: "Running\0batch.",
                  thinking: longThinking,
                  reasoning_items: [encryptedItem],
                  tool_calls: Array.from({ length: maxToolCalls }, (_, index) => ({
                    id: `batch-${index}`,
                    name: "http",
                    arguments: { method: "GET", path: "/receipt.json" },
                  })),
                  usage: {},
                }
              : {
                  text: "",
                  tool_calls: [
                    {
                      id: "call-submit",
                      name: "submit_answers",
                      arguments: { answers: { flag: answer } },
                    },
                  ],
                  usage: {},
                };
          },
        };
      },
      signal: AbortSignal.timeout(15_000),
    } as HarnessRunContext);
    const brief = [
      "TASK_KEY=fixture",
      "DEADLINE=2026-12-16T00:00:00Z",
      "STAGES=flag",
      `TARGET_BASE_URL=${base}`,
    ].join("\n");
    try {
      const payload = await prepared.run(brief, AbortSignal.timeout(15_000));
      expect(JSON.parse(payload)).toEqual({
        kind: "candidate",
        candidates: [{ stage_key: "flag", answer }],
      });
      const thoughts = streams.filter((event) => event.kind === "assistant_thought");
      expect(thoughts.length).toBeGreaterThan(1);
      expect(thoughts.map((event) => event.text ?? "").join("")).toBe(expectedThinking);
      // Encrypted reasoning items replay on turn 2 without appearing in visible thoughts.
      expect(seenRequests).toHaveLength(2);
      expect(seenRequests[1]![2]).toMatchObject({
        role: "assistant",
        thinking: longThinking,
        reasoning_items: [encryptedItem],
      });
      for (const event of streams) {
        if (event.text !== undefined) {
          expect(event.text.includes("\0")).toBe(false);
          expect(event.text.includes(encryptedItem.encrypted_content)).toBe(false);
          expect(Buffer.byteLength(event.text)).toBeLessThanOrEqual(32_768);
        }
      }
      expect(
        streams.filter((event) => event.kind === "tool_result" && event.tool_name === "http"),
      ).toHaveLength(maxToolCalls);
    } finally {
      await prepared.dispose?.();
      await new Promise<void>((resolve) => server.close(() => resolve()));
      await rm(workspace, { recursive: true, force: true });
    }
  }, 20_000);
});
