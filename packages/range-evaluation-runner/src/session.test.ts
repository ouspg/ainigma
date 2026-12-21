import { spawn } from "node:child_process";
import { randomUUID } from "node:crypto";
import { mkdtemp, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { Readable } from "node:stream";
import { pathToFileURL } from "node:url";
import { describe, expect, it, vi } from "vite-plus/test";
import { frames, readFrame } from "./frames.ts";
import { createHost } from "./host.ts";
import type { ModelProvider } from "./model.ts";
import { runSession } from "./session.ts";
import { instanceSchema } from "./lifecycle.ts";
import { runHarness } from "./harness.ts";
import { policy } from "./fixture-policy.ts";

const instance = instanceSchema.parse(randomUUID());
const url = `https://${instance}.targets.test:55401/\n`;
const invoice = { number: 42, amount: 25 };
const { coordinate } = createHost(policy);
const assignment = {
  task_key: policy.taskKey(invoice),
  release_id: randomUUID(),
  task_id: randomUUID(),
  key: "ra_" + "b".repeat(64),
};

describe("JSON channel", () => {
  it("handles fragmented UTF-8 but rejects unterminated and oversized records", async () => {
    const bytes = Buffer.from('{"name":"ä"}\n');
    const input = frames(Readable.from([bytes.subarray(0, 10), bytes.subarray(10)]));
    expect(await readFrame(input)).toEqual({ name: "ä" });
    for (const line of ['{"a":1}', " ".repeat(32769) + "\n", "private\n"]) {
      await expect(readFrame(frames(Readable.from([Buffer.from(line)])))).rejects.toThrow(
        /Truncated|Oversized|Malformed/,
      );
    }
  });
});

it("reuses the transport and provider contract for a different task and harness", async () => {
  const dir = await mkdtemp(join(tmpdir(), "harness-"));
  const file = join(dir, "invoice.mjs");
  const serve = new URL("./serve.ts", import.meta.url);
  try {
    vi.stubEnv("RANGE_DATABASE_URL", "private");
    vi.stubEnv("RANGE_PUBLISHABLE_KEY", randomUUID());
    vi.stubEnv("PGPASSWORD", "private");
    await writeFile(
      file,
      `
      import { serveHarness } from ${JSON.stringify(serve.href)};
      if (process.env.RANGE_DATABASE_URL || process.env.RANGE_PUBLISHABLE_KEY || process.env.PGPASSWORD)
        process.exit(1);
      await serveHarness(async (input, model, signal) => {
        const response = await model.infer("Review " + input, signal);
        return response.text === "yes" ? "approve" : "reject";
      });
    `,
    );
    const provider: ModelProvider = {
      id: "stub",
      async infer(prompt) {
        expect(prompt).toBe("Review invoice");
        return { text: "yes", usage: { input_tokens: 2 } };
      },
    };
    const run = (approved: string) =>
      runSession(pathToFileURL(file), "invoice", approved, provider, AbortSignal.timeout(5000));
    await expect(run("Review invoice")).resolves.toEqual({
      result: "approve",
      usage: { input_tokens: 2 },
    });
    await expect(run("Unexpected prompt")).rejects.toThrow();
  } finally {
    vi.unstubAllEnvs();
    await rm(dir, { recursive: true, force: true });
  }
}, 12_000);

describe("host handoff", () => {
  it("rejects an unknown harness before sending any assignment", async () => {
    const child = spawn(
      process.execPath,
      [
        "-e",
        `
      console.log('{"type":"ready","harness":"unknown"}');
      process.stdin.once("data", () => process.exit(2));
    `,
      ],
      { env: {} },
    );
    await expect(
      coordinate(
        child,
        assignment,
        { id: "stub", infer: async () => ({ text: "", usage: {} }) },
        AbortSignal.timeout(3000),
      ),
    ).rejects.toThrow("Evaluation failed during startup");
    expect(child.exitCode).toBe(0);
  });
  it("rebuilds the prompt and receives only the completed run and measurements", async () => {
    const result = {
      type: "result",
      run_id: randomUUID(),
      status: "solved",
      points: 12,
      attempts: 1,
      activity: [{ method: "POST", status: 201, sent: 25, received: 12, duration_ms: 2 }],
    };
    const child = spawn(
      process.execPath,
      [
        "-e",
        `
        console.log('{"type":"ready","harness":"invoice-review"}');
        process.stdin.once("data", () => {
          console.log(JSON.stringify({ type: "inference", instance: "${instance}", task: ${JSON.stringify(invoice)} }));
          process.stdin.once("data", (chunk) => {
            if (JSON.parse(chunk).text !== '{"approve":true}') process.exit(2);
            console.log(JSON.stringify(${JSON.stringify(result)}));
            process.stdin.destroy();
          });
        });
      `,
      ],
      { env: {} },
    );
    const usage = { input_tokens: 3 };
    const prompts: string[] = [];
    const completed = await coordinate(
      child,
      assignment,
      {
        id: "stub",
        async infer(prompt) {
          prompts.push(prompt);
          return { text: '{"approve":true}', usage };
        },
      },
      AbortSignal.timeout(3000),
    );
    expect(prompts).toEqual([url + policy.prompt(invoice)]);
    expect(completed).toStrictEqual({ result, usage, duration_ms: expect.any(Number) });
  });
  it.each([
    "foreign URL",
    "wrong task",
    "private field",
    "foreign prompt",
    "provider failure",
    "interrupted",
  ])(
    "stops delegation and waits for cooperative cleanup on %s",
    async (failure) => {
      const stop = new AbortController();
      const request = {
        type: "inference",
        instance: failure === "foreign URL" ? "https://example.invalid/" : instance,
        task: failure === "private field" ? { ...invoice, key: assignment.key } : invoice,
        ...(failure === "foreign prompt" ? { prompt: "unapproved" } : {}),
      };
      const worker = spawn(
        process.execPath,
        [
          "-e",
          `
        console.log('{"type":"ready","harness":"invoice-review"}');
        process.stdin.once("data", (chunk) => {
          if (Object.hasOwn(JSON.parse(chunk), "task_key")) process.exit(2);
          console.log(JSON.stringify(${JSON.stringify(request)}));
        });
        process.stdin.on("end", () => setTimeout(() => process.exit(1), 50));
      `,
        ],
        { env: {} },
      );
      let called = false;
      const task =
        failure === "wrong task" ? { ...assignment, task_key: "invoice-43" } : assignment;
      const pending = coordinate(
        worker,
        task,
        {
          id: "stub",
          infer(prompt, signal) {
            called = prompt === url + policy.prompt(invoice);
            if (failure === "interrupted") {
              stop.abort();
              signal.throwIfAborted();
            }
            return Promise.reject(new Error("private provider failure"));
          },
        },
        stop.signal,
      );
      const approved = failure === "provider failure" || failure === "interrupted";
      await expect(pending).rejects.toThrow(
        approved ? "Evaluation failed during provider" : "Evaluation failed during provisioning",
      );
      expect(called).toBe(approved);
      expect(worker.exitCode).toBe(1);
      expect(worker.signalCode).toBeNull();
    },
    10_000,
  );
});

describe("typed harness subprocess", () => {
  const entry = new URL("./fixture-harness.ts", import.meta.url);
  function trial(text: string, amount = 25) {
    return runHarness(
      policy,
      entry,
      instance,
      { ...invoice, amount },
      {
        id: "deterministic",
        async infer(prompt) {
          expect(prompt).toBe(url + "Approve an invoice of " + amount + "?");
          return { text, usage: { cache_read_tokens: 0 } };
        },
      },
      AbortSignal.timeout(5000),
    );
  }
  it("round trips a decision and preserves measured zero versus unknown", async () => {
    await expect(trial('{"approve":true}')).resolves.toEqual({
      decision: { approve: true },
      usage: { cache_read_tokens: 0 },
    });
  }, 8000);
  it.each([
    ['{"approve":true}', 101],
    ['{"approve":true,"extra":1}', 25],
    ["invalid", 25],
  ] as const)(
    "rejects an invalid decision %s at amount %i",
    async (text, amount) => {
      await expect(trial(text, amount)).rejects.toThrow(/ACP/);
    },
    8000,
  );
});
