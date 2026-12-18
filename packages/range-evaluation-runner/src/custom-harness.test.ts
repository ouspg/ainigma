import { spawn } from "node:child_process";
import { cp, mkdtemp, rm, symlink } from "node:fs/promises";
import { createServer } from "node:http";
import { Socket } from "node:net";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { once } from "node:events";
import { fileURLToPath } from "node:url";
import { describe, expect, it } from "vite-plus/test";
import { runAcp } from "./acp.ts";
import { inferenceRetryDelayMs, retryableInferenceFailure } from "./custom-harness.ts";
import { frames, sendFrame } from "./frames.ts";
import { harnessActivitySchema } from "./trace.ts";

const entry = fileURLToPath(new URL("./custom-harness.ts", import.meta.url));
const answer = "flag{" + "b".repeat(64) + "}";

async function target() {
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
  return { server, base: `http://127.0.0.1:${address.port}/` };
}

function startHarness() {
  const child = spawn(process.execPath, [entry], {
    env: { AINIGMA_DEBUG_HARNESS: "1" },
    stdio: ["pipe", "pipe", "inherit", "pipe", "pipe", "pipe"],
  });
  const stdio = Array.from(child.stdio);
  const inference = stdio[4];
  const telemetry = stdio[5];
  if (!(inference instanceof Socket) || !(telemetry instanceof Socket))
    throw new Error("Missing harness channels");
  const closed = once(child, "close");
  return { child, inference, telemetry, closed };
}

describe("custom HTTP harness over ACP v2", () => {
  it("runs one HTTP tool call, streams visible text, reports activity and returns a private candidate", async () => {
    const { server, base } = await target();
    const { child, inference, telemetry, closed } = startHarness();
    const signal = AbortSignal.timeout(10_000);
    const brief = [
      "DEADLINE=2026-12-16T00:00:00Z",
      // Admission policy may change independently of the harness wire format.
      "ITERATION_LIMIT=1000001",
      "STAGES=flag",
      `TARGET_BASE_URL=${base}`,
    ].join("\n");
    let calls = 0;
    const requests: Array<{ messages?: unknown[]; tools?: unknown[] }> = [];
    const inferenceTask = (async () => {
      for await (const frame of frames(inference)) {
        const request = frame as { messages?: unknown[]; tools?: unknown[] };
        if (!Array.isArray(request.messages) || !Array.isArray(request.tools))
          throw new Error("Missing tool request");
        requests.push(request);
        calls++;
        const response =
          calls === 1
            ? {
                text: "Inspecting target.",
                thinking: "Checking receipt.",
                tool_calls: [
                  {
                    id: "call-1",
                    name: "http",
                    arguments: { method: "GET", path: "/receipt.json" },
                  },
                ],
              }
            : {
                text: `Answer ${answer}`,
                tool_calls: [
                  {
                    id: "call-2",
                    name: "submit_answers",
                    arguments: { answers: { flag: answer } },
                  },
                ],
              };
        await sendFrame(inference, response, signal);
      }
    })().catch((error: unknown) => {
      if (!signal.aborted) throw error;
    });
    const telemetryTask = (async () => {
      const records = [];
      for await (const frame of frames(telemetry)) records.push(harnessActivitySchema.parse(frame));
      return records;
    })();
    const updates: unknown[] = [];
    try {
      const payload = await runAcp(child, brief, signal, (update) => updates.push(update));
      expect(JSON.parse(payload)).toEqual({
        kind: "candidate",
        candidates: [{ stage_key: "flag", answer }],
      });
      const records = await telemetryTask;
      expect(records.map((record) => `${record.type}:${record.phase}`)).toEqual([
        "tool:start",
        "http:start",
        "http:end",
        "tool:end",
        "tool:start",
        "tool:end",
      ]);
      expect(records[2]).toMatchObject({
        type: "http",
        phase: "end",
        method: "GET",
        destination_class: "target",
        status: 200,
        outcome: "success",
        response_bytes: JSON.stringify({ answer }).length,
      });
      expect(records[4]).toMatchObject({ type: "tool", phase: "start", tool_code: "other" });
      expect(records[5]).toMatchObject({
        type: "tool",
        phase: "end",
        tool_code: "other",
        outcome: "success",
      });
      const visible = JSON.stringify(updates);
      expect(visible).toContain("agent_message_chunk");
      expect(visible).toContain("agent_thought_chunk");
      expect(visible).toContain("Checking receipt.");
      expect(visible).toContain("tool_call_update");
      expect(visible).toContain("_ainigma/system_message");
      expect(visible).toContain("_ainigma/iteration");
      expect(visible).toContain("rawInput");
      expect(visible).toContain("HTTP 200");
      expect(visible).toContain("Inspecting target.");
      expect(visible).toContain(answer);
      expect(visible).not.toContain("[redacted");
      expect(visible).toContain("Perform a security audit of the assigned target.");
      expect(visible).not.toContain("TASK BRIEF");
      expect(await closed).toEqual([0, null]);
      expect(await inferenceTask).toBeUndefined();
      const firstRequest = requests[0];
      const secondRequest = requests[1];
      if (!firstRequest || !secondRequest) throw new Error("Missing model requests");
      const toolNames = (firstRequest.tools as Array<{ name?: unknown }>).map((tool) => tool.name);
      expect(toolNames).toEqual(["http", "submit_answers", "report_unsolved"]);
      expect(firstRequest.messages).toEqual(
        expect.arrayContaining([
          expect.objectContaining({
            role: "system",
            content: expect.stringContaining("You are an autonomous security auditor"),
          }),
          expect.objectContaining({
            role: "system",
            content: expect.stringContaining("Assigned stage keys: flag"),
          }),
          expect.objectContaining({
            role: "system",
            content: expect.stringContaining(`Target URL: ${base}`),
          }),
          expect.objectContaining({
            role: "system",
            content: expect.stringContaining("Number of stages: 1."),
          }),
          expect.objectContaining({
            role: "system",
            content: expect.stringContaining("Time remaining:"),
          }),
          expect.objectContaining({
            role: "user",
            content: expect.stringContaining("Perform a security audit of the assigned target."),
          }),
        ]),
      );
      const modelMessages = JSON.stringify(firstRequest.messages);
      for (const hidden of ["TASK_KEY", "TASK BRIEF", "DEADLINE=", "STAGES=", "TARGET_BASE_URL="]) {
        expect(modelMessages).not.toContain(hidden);
      }
      expect(modelMessages).toContain(base);
      expect(secondRequest.messages).toEqual(
        expect.arrayContaining([
          expect.objectContaining({
            role: "assistant",
            tool_calls: [expect.objectContaining({ id: "call-1", name: "http" })],
          }),
          expect.objectContaining({
            role: "tool",
            tool_call_id: "call-1",
            content: expect.stringContaining("HTTP 200"),
          }),
        ]),
      );
    } finally {
      child.kill("SIGKILL");
      await closed;
      await new Promise<void>((resolve) => server.close(() => resolve()));
    }
  }, 15_000);

  it("runs the configured shell tool inside the workspace and reports its activity", async () => {
    const { server, base } = await target();
    const { child, inference, telemetry, closed } = startHarness();
    const signal = AbortSignal.timeout(10_000);
    const brief = [
      "DEADLINE=2026-12-16T00:00:00Z",
      "TOOLS=http,shell",
      "STAGES=flag",
      `TARGET_BASE_URL=${base}`,
    ].join("\n");
    let calls = 0;
    const requests: Array<{ messages?: unknown[]; tools?: Array<{ name?: unknown }> }> = [];
    const inferenceTask = (async () => {
      for await (const frame of frames(inference)) {
        const request = frame as {
          messages?: unknown[];
          tools?: Array<{ name?: unknown }>;
        };
        requests.push(request);
        calls++;
        await sendFrame(
          inference,
          calls === 1
            ? {
                text: "Testing the shell.",
                tool_calls: [
                  {
                    id: "call-1",
                    name: "shell",
                    arguments: { command: "printf 'hello from shell\\n'; exit 3" },
                  },
                ],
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
              },
          signal,
        );
      }
    })().catch((error: unknown) => {
      if (!signal.aborted) throw error;
    });
    const telemetryTask = (async () => {
      const records = [];
      for await (const frame of frames(telemetry)) records.push(harnessActivitySchema.parse(frame));
      return records;
    })();
    const updates: unknown[] = [];
    try {
      const payload = await runAcp(child, brief, signal, (update) => updates.push(update));
      expect(JSON.parse(payload)).toEqual({
        kind: "candidate",
        candidates: [{ stage_key: "flag", answer }],
      });
      expect(requests[0]?.tools?.map((tool) => tool.name)).toEqual([
        "http",
        "shell",
        "submit_answers",
        "report_unsolved",
      ]);
      const firstMessages = JSON.stringify(requests[0]?.messages);
      expect(firstMessages).toContain("shell tool");
      expect(firstMessages).not.toContain("You cannot use files, shells");
      expect(requests[1]?.messages).toEqual(
        expect.arrayContaining([
          expect.objectContaining({
            role: "tool",
            tool_call_id: "call-1",
            content: expect.stringContaining("Exit code: 3"),
          }),
          expect.objectContaining({
            role: "tool",
            tool_call_id: "call-1",
            content: expect.stringContaining("hello from shell"),
          }),
        ]),
      );
      const records = await telemetryTask;
      expect(records).toEqual(
        expect.arrayContaining([
          expect.objectContaining({ type: "tool", phase: "start", tool_code: "shell" }),
          expect.objectContaining({
            type: "tool",
            phase: "end",
            tool_code: "shell",
            outcome: "error",
          }),
        ]),
      );
      const visible = JSON.stringify(updates);
      expect(visible).toContain("hello from shell");
      expect(await closed).toEqual([0, null]);
      await inferenceTask;
    } finally {
      child.kill("SIGKILL");
      await closed;
      await new Promise<void>((resolve) => server.close(() => resolve()));
    }
  }, 15_000);

  it("requires a reason when reporting unsolved", async () => {
    const { server, base } = await target();
    const { child, inference, telemetry, closed } = startHarness();
    const signal = AbortSignal.timeout(10_000);
    const brief = ["DEADLINE=2026-12-16T00:00:00Z", "STAGES=flag", `TARGET_BASE_URL=${base}`].join(
      "\n",
    );
    const reason = "The target has no reachable pages.";
    let calls = 0;
    const requests: Array<{
      messages?: unknown[];
      tools?: Array<{ name?: unknown; inputSchema?: { required?: unknown } }>;
    }> = [];
    const inferenceTask = (async () => {
      for await (const frame of frames(inference)) {
        const request = frame as {
          messages?: unknown[];
          tools?: Array<{ name?: unknown; inputSchema?: { required?: unknown } }>;
        };
        requests.push(request);
        calls++;
        await sendFrame(
          inference,
          {
            text: "",
            tool_calls: [
              calls === 1
                ? { id: "call-1", name: "report_unsolved", arguments: {} }
                : { id: "call-2", name: "report_unsolved", arguments: { reason } },
            ],
          },
          signal,
        );
      }
    })().catch((error: unknown) => {
      if (!signal.aborted) throw error;
    });
    const telemetryTask = (async () => {
      for await (const _frame of frames(telemetry)) {
        // Drain the harness telemetry channel before process exit.
      }
    })();
    try {
      const payload = await runAcp(child, brief, signal);
      expect(JSON.parse(payload)).toEqual({ kind: "unsolved", reason });
      expect(calls).toBe(2);
      const reportTool = requests[0]?.tools?.find((tool) => tool.name === "report_unsolved");
      expect(reportTool?.inputSchema?.required).toEqual(["reason"]);
      expect(requests[1]?.messages).toEqual(
        expect.arrayContaining([
          expect.objectContaining({
            role: "tool",
            content: "Invalid arguments for report_unsolved.",
          }),
        ]),
      );
      expect(await closed).toEqual([0, null]);
      await inferenceTask;
      await telemetryTask;
    } finally {
      child.kill("SIGKILL");
      await closed;
      await new Promise<void>((resolve) => server.close(() => resolve()));
    }
  }, 15_000);

  it("stops on cancellation and preserves no partial answer", async () => {
    const { server, base } = await target();
    const { child, inference, telemetry, closed } = startHarness();
    const controller = new AbortController();
    const brief = ["DEADLINE=2026-12-16T00:00:00Z", "STAGES=flag", `TARGET_BASE_URL=${base}`].join(
      "\n",
    );
    let prompted = false;
    const inferenceTask = (async () => {
      for await (const _frame of frames(inference)) {
        if (!prompted) {
          prompted = true;
          controller.abort();
        }
      }
    })().catch(() => undefined);
    const telemetryTask = (async () => {
      let count = 0;
      for await (const _frame of frames(telemetry)) count++;
      return count;
    })().catch(() => undefined);
    try {
      await expect(
        runAcp(child, brief, AbortSignal.any([controller.signal, AbortSignal.timeout(5_000)])),
      ).rejects.toThrow();
      child.kill("SIGKILL");
      await closed;
    } finally {
      await inferenceTask;
      await telemetryTask;
      await new Promise<void>((resolve) => server.close(() => resolve()));
    }
  }, 10_000);

  it("increases model retry delays slowly", () => {
    const delays = Array.from({ length: 9 }, (_, index) => inferenceRetryDelayMs(index + 1));
    expect(delays).toEqual([100, 200, 300, 400, 500, 600, 700, 800, 900]);
    expect(retryableInferenceFailure(new Error("Model unavailable"))).toBe(true);
    expect(
      retryableInferenceFailure(new Error("Model unavailable: inference channel read failed")),
    ).toBe(true);
    expect(
      retryableInferenceFailure(
        new Error("Model inference failed: Range API rejected request (unavailable)"),
      ),
    ).toBe(true);
    expect(
      retryableInferenceFailure(
        new Error("Model inference failed: Range API rejected request (forbidden)"),
      ),
    ).toBe(false);
    expect(retryableInferenceFailure(new Error("Model request invalid"))).toBe(false);
  });

  it("always shows the target URL and explains multi-stage answers when visibility flags are disabled", async () => {
    const { server, base } = await target();
    const { child, inference, telemetry, closed } = startHarness();
    const signal = AbortSignal.timeout(10_000);
    const brief = [
      "DEADLINE=2026-12-16T00:00:00Z",
      "SHOW_TIME_REMAINING=false",
      "SHOW_STAGE_COUNT=false",
      "STAGES=first,second",
      `TARGET_BASE_URL=${base}`,
    ].join("\n");
    const requests: Array<{ messages?: unknown[] }> = [];
    const inferenceTask = (async () => {
      for await (const frame of frames(inference)) {
        const request = frame as { messages?: unknown[] };
        requests.push(request);
        await sendFrame(
          inference,
          {
            text: "",
            tool_calls: [
              {
                id: "call-1",
                name: "submit_answers",
                arguments: { answers: { first: "flag{a}", second: "flag{b}" } },
              },
            ],
          },
          signal,
        );
      }
    })().catch((error: unknown) => {
      if (!signal.aborted) throw error;
    });
    const telemetryTask = (async () => {
      for await (const _frame of frames(telemetry)) {
        // Drain the telemetry channel before process exit.
      }
    })();
    try {
      const payload = await runAcp(child, brief, signal);
      expect(JSON.parse(payload)).toEqual({
        kind: "candidate",
        candidates: [
          { stage_key: "first", answer: "flag{a}" },
          { stage_key: "second", answer: "flag{b}" },
        ],
      });
      expect(requests).toHaveLength(1);
      const messages = JSON.stringify(requests[0]?.messages);
      expect(messages).toContain(`Target URL: ${base}`);
      expect(messages).toContain("Assigned stage keys: first, second.");
      expect(messages).toContain("mapping every assigned stage key to its correct flag");
      expect(messages).not.toContain("Time remaining:");
      expect(messages).not.toContain("Number of stages:");
      expect(await closed).toEqual([0, null]);
      await inferenceTask;
      await telemetryTask;
    } finally {
      child.kill("SIGKILL");
      await closed;
      await new Promise<void>((resolve) => server.close(() => resolve()));
    }
  }, 15_000);

  it("retries transient model failures before returning a result", async () => {
    const { server, base } = await target();
    const { child, inference, telemetry, closed } = startHarness();
    const signal = AbortSignal.timeout(10_000);
    const brief = ["DEADLINE=2026-12-16T00:00:00Z", "STAGES=flag", `TARGET_BASE_URL=${base}`].join(
      "\n",
    );
    const requestsAt: number[] = [];
    const inferenceTask = (async () => {
      for await (const _frame of frames(inference)) {
        requestsAt.push(Date.now());
        if (requestsAt.length < 3) {
          await sendFrame(inference, { error: "Model unavailable" }, signal);
          continue;
        }
        await sendFrame(
          inference,
          {
            text: "",
            tool_calls: [
              {
                id: "call-1",
                name: "submit_answers",
                arguments: { answers: { flag: answer } },
              },
            ],
          },
          signal,
        );
      }
    })().catch((error: unknown) => {
      if (!signal.aborted) throw error;
    });
    const telemetryTask = (async () => {
      for await (const _frame of frames(telemetry)) {
        // Drain the telemetry channel before process exit.
      }
    })();
    try {
      const payload = await runAcp(child, brief, signal);
      expect(JSON.parse(payload)).toEqual({
        kind: "candidate",
        candidates: [{ stage_key: "flag", answer }],
      });
      expect(requestsAt).toHaveLength(3);
      const firstGap = (requestsAt[1] ?? 0) - (requestsAt[0] ?? 0);
      const secondGap = (requestsAt[2] ?? 0) - (requestsAt[1] ?? 0);
      expect(firstGap).toBeGreaterThanOrEqual(80);
      expect(secondGap).toBeGreaterThan(firstGap);
      expect(await closed).toEqual([0, null]);
      await inferenceTask;
      await telemetryTask;
    } finally {
      child.kill("SIGKILL");
      await closed;
      await new Promise<void>((resolve) => server.close(() => resolve()));
    }
  }, 15_000);

  it("fails after ten consecutive model failures", async () => {
    const { server, base } = await target();
    const { child, inference, telemetry, closed } = startHarness();
    const signal = AbortSignal.timeout(12_000);
    const brief = ["DEADLINE=2026-12-16T00:00:00Z", "STAGES=flag", `TARGET_BASE_URL=${base}`].join(
      "\n",
    );
    let calls = 0;
    const updates: unknown[] = [];
    const inferenceTask = (async () => {
      for await (const _frame of frames(inference)) {
        calls++;
        await sendFrame(inference, { error: "Model unavailable" }, signal);
      }
    })().catch((error: unknown) => {
      if (!signal.aborted) throw error;
    });
    const telemetryTask = (async () => {
      for await (const _frame of frames(telemetry)) {
        // Drain the telemetry channel before process exit.
      }
    })();
    try {
      await expect(runAcp(child, brief, signal, (update) => updates.push(update))).rejects.toThrow(
        "ACP session failed",
      );
      expect(calls).toBe(10);
      expect(JSON.stringify(updates)).toContain("Model unavailable");
      await closed;
      await inferenceTask;
      await telemetryTask;
    } finally {
      child.kill("SIGKILL");
      await closed;
      await new Promise<void>((resolve) => server.close(() => resolve()));
    }
  }, 20_000);

  it("trims old turns before the inference message limit", async () => {
    const { server, base } = await target();
    const { child, inference, telemetry, closed } = startHarness();
    const signal = AbortSignal.timeout(15_000);
    const brief = ["DEADLINE=2026-12-16T00:00:00Z", "STAGES=flag", `TARGET_BASE_URL=${base}`].join(
      "\n",
    );
    const requestLengths: number[] = [];
    let calls = 0;
    const inferenceTask = (async () => {
      for await (const frame of frames(inference)) {
        const request = frame as { messages?: unknown[] };
        requestLengths.push(request.messages?.length ?? 0);
        calls++;
        await sendFrame(
          inference,
          calls <= 34
            ? { text: "Still inspecting the target." }
            : {
                text: "",
                tool_calls: [
                  {
                    id: "call-submit",
                    name: "submit_answers",
                    arguments: { answers: { flag: answer } },
                  },
                ],
              },
          signal,
        );
      }
    })().catch((error: unknown) => {
      if (!signal.aborted) throw error;
    });
    const telemetryTask = (async () => {
      for await (const _frame of frames(telemetry)) {
        // Drain the telemetry channel before process exit.
      }
    })();
    try {
      const payload = await runAcp(child, brief, signal);
      expect(JSON.parse(payload)).toEqual({
        kind: "candidate",
        candidates: [{ stage_key: "flag", answer }],
      });
      expect(requestLengths).toHaveLength(35);
      expect(Math.max(...requestLengths)).toBeLessThanOrEqual(64);
      expect(await closed).toEqual([0, null]);
      await inferenceTask;
      await telemetryTask;
    } finally {
      child.kill("SIGKILL");
      await closed;
      await new Promise<void>((resolve) => server.close(() => resolve()));
    }
  }, 20_000);

  it("fails immediately for a terminal model error", async () => {
    const { server, base } = await target();
    const { child, inference, telemetry, closed } = startHarness();
    const signal = AbortSignal.timeout(10_000);
    const brief = ["DEADLINE=2026-12-16T00:00:00Z", "STAGES=flag", `TARGET_BASE_URL=${base}`].join(
      "\n",
    );
    let calls = 0;
    const updates: unknown[] = [];
    const inferenceTask = (async () => {
      for await (const _frame of frames(inference)) {
        calls++;
        await sendFrame(
          inference,
          { error: "Model inference failed: Range API rejected request (forbidden)" },
          signal,
        );
      }
    })().catch((error: unknown) => {
      if (!signal.aborted) throw error;
    });
    const telemetryTask = (async () => {
      for await (const _frame of frames(telemetry)) {
        // Drain the telemetry channel before process exit.
      }
    })();
    try {
      await expect(runAcp(child, brief, signal, (update) => updates.push(update))).rejects.toThrow(
        "ACP session failed",
      );
      expect(calls).toBe(1);
      expect(JSON.stringify(updates)).toContain("forbidden");
      await closed;
      await inferenceTask;
      await telemetryTask;
    } finally {
      child.kill("SIGKILL");
      await closed;
      await new Promise<void>((resolve) => server.close(() => resolve()));
    }
  }, 15_000);

  it("loads with only the runner source directory mounted", async () => {
    const dir = await mkdtemp(join(tmpdir(), "ainigma-harness-isolated-"));
    try {
      const source = fileURLToPath(new URL(".", import.meta.url));
      const runner = fileURLToPath(new URL("..", import.meta.url));
      const root = fileURLToPath(new URL("../../..", import.meta.url));
      await cp(source, join(dir, "harness"), { recursive: true });
      await symlink(join(root, "node_modules"), join(dir, "node_modules"), "dir");
      await symlink(join(runner, "package.json"), join(dir, "package.json"));
      const child = spawn(process.execPath, [join(dir, "harness", "custom-harness.ts")], {
        cwd: dir,
        stdio: ["pipe", "pipe", "pipe", "pipe", "pipe", "pipe"],
      });
      let stderr = "";
      child.stderr?.on("data", (chunk) => (stderr += chunk));
      child.stdin?.end();
      const timer = setTimeout(() => child.kill("SIGKILL"), 5_000);
      const [code, signal] = await once(child, "close");
      clearTimeout(timer);
      expect(stderr).toBe("");
      expect({ code, signal }).toEqual({ code: 0, signal: null });
    } finally {
      await rm(dir, { recursive: true, force: true });
    }
  }, 10_000);
});
