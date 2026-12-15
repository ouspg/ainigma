import { spawnSync } from "node:child_process";
import { randomUUID } from "node:crypto";
import { mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { fileURLToPath } from "node:url";
import { describe, expect, it } from "vite-plus/test";
import { summarize } from "./report.ts";

const task = { task_id: randomUUID(), task_key: "invoice-a" };
const read = { method: "GET", status: 200, sent: 0, received: 200, duration_ms: 10 };
const submit = { ...read, method: "POST", sent: 42 };
const solved = {
  ...task,
  run_id: randomUUID(),
  status: "solved",
  points: 37,
  attempts: 1,
  elapsed_ms: 400,
  time_to_solve_ms: 123,
  inference_ms: 90,
  activity: [read, submit],
  usage: { input_tokens: 70, output_tokens: 2, cache_read_tokens: 0 },
};
const unsolved = {
  ...solved,
  run_id: randomUUID(),
  status: "unsolved",
  attempts: 0,
  points: 0,
  time_to_solve_ms: null,
  activity: [read],
  usage: { input_tokens: 30, reasoning_tokens: 0 },
};
const pilot = {
  kind: "local-evaluation",
  schema_version: 1,
  harness: "invoice-review",
  duration_seconds: 90,
  manifest_digest: "a".repeat(64),
  release_id: randomUUID(),
  provider: "codex:0.171.0:gpt-6.2-sol",
  trials: [solved, unsolved, { ...task, status: "failed" }, { ...task, status: "pending" }],
};

describe("offline evaluation report", () => {
  it("counts every planned repetition and exposes only aggregates with per-metric coverage", () => {
    expect(summarize(pilot)).toStrictEqual({
      kind: "local-evaluation-summary",
      schema_version: 1,
      planned: 4,
      solved: 1,
      unsolved: 1,
      failed: 1,
      pending: 1,
      solve_fraction: 0.25,
      points: 37,
      timed_solves: 1,
      median_time_to_solve_ms: 123,
      elapsed_ms: { measured: 2, subtotal: 800 },
      inference_ms: { measured: 2, subtotal: 180 },
      http_requests: { measured: 2, subtotal: 3 },
      usage: {
        input_tokens: { measured: 2, subtotal: 100 },
        output_tokens: { measured: 1, subtotal: 2 },
        cache_read_tokens: { measured: 1, subtotal: 0 },
        cache_write_tokens: { measured: 0, subtotal: null },
        reasoning_tokens: { measured: 1, subtotal: 0 },
        tool_calls: { measured: 0, subtotal: null },
      },
    });
  });

  it("records the same ChatGPT model separately from the adapter and selected harness", () => {
    const current = {
      ...pilot,
      schema_version: 2,
      adapter: pilot.harness,
      provider: "chatgpt:test-model",
      harness: "ainigma-acp-v2",
    };
    const codex = { ...current, harness: "codex", harness_version: "0.171.0" };
    expect(summarize(current)).toEqual(summarize(codex));
    for (const report of [current, codex]) {
      expect(summarize({ ...report, effort: "high" })).toEqual(summarize(report));
    }
    for (const bad of [
      { ...current, effort: "" },
      { ...codex, effort: "x".repeat(33) },
      { ...pilot, effort: "high" },
      { ...current, harness: "codex" },
      { ...codex, provider: pilot.provider },
      { ...current, adapter: undefined },
      { ...current, harness_version: "0.171.0" },
    ])
      expect(() => summarize(bad)).toThrow();
  });

  it("accepts a direct ChatGPT model without treating it as a Codex run", () => {
    expect(summarize({ ...pilot, provider: "chatgpt:test-model" })).toEqual(summarize(pilot));
    for (const id of ["chatgpt:", "chatgpt:first:second", "chatgpt:a/b"]) {
      expect(() => summarize({ ...pilot, provider: id })).toThrow();
    }
  });

  it("calculates the median only for timed solves, including zero", () => {
    const trials = [
      solved,
      unsolved,
      { ...solved, run_id: randomUUID(), time_to_solve_ms: 0 },
      { ...solved, run_id: randomUUID(), time_to_solve_ms: null },
    ];
    expect(summarize({ ...pilot, trials })).toMatchObject({
      solved: 3,
      timed_solves: 2,
      median_time_to_solve_ms: 61.5,
      points: 111,
    });
    expect(
      summarize({
        ...pilot,
        provider: "codex-subagent",
        trials: [{ ...unsolved, usage: {} }],
      }),
    ).toMatchObject({
      solve_fraction: 0,
      median_time_to_solve_ms: null,
      usage: { input_tokens: { measured: 0, subtotal: null } },
    });
  });

  it("keeps an interrupted plan with no finished runs and no invented measurements", () => {
    const trials = [
      { ...task, status: "failed" },
      { task_id: randomUUID(), task_key: "invoice-c", status: "pending" },
    ];
    expect(summarize({ ...pilot, trials })).toMatchObject({
      planned: 2,
      failed: 1,
      pending: 1,
      solved: 0,
      elapsed_ms: { measured: 0, subtotal: null },
      http_requests: { measured: 0, subtotal: null },
    });
  });

  it("rejects foreign schemas, identifiers, private fields and empty plans", () => {
    for (const change of [
      { schema_version: 2 },
      { manifest_digest: "secret" },
      { release_id: "secret" },
      { duration_seconds: 0 },
      { kind: "benchmark" },
      { harness: "bad harness" },
      { provider: "codex:0.171.0:" + "a".repeat(65) },
      { provider: "codex:0.171.1:gpt-6.2-sol" },
      { prompt: "secret" },
      { trials: [] },
    ])
      expect(() => summarize({ ...pilot, ...change })).toThrow(/^Invalid local evaluation$/);
  });

  it("rejects duplicated runs, mismatched tasks, inconsistent outcomes and unsafe counters", () => {
    for (const change of [
      { run_id: solved.run_id },
      { task_id: randomUUID() },
      { task_key: "invoice-b" },
      { task_key: "invalid key", task_id: randomUUID() },
      { points: 0 },
      { points: 2 ** 32 },
      { attempts: 0 },
      { status: "unsolved" },
      { status: "failed" },
      { status: "pending" },
      { time_to_solve_ms: 401 },
      { elapsed_ms: 90_001 },
      { inference_ms: -1 },
      { activity: [{ ...read, status: 401 }] },
      { activity: [{ ...read, method: "unknown" }] },
      { activity: [read, { ...submit, answer: "secret" }] },
      { usage: { input_tokens: Number.MAX_SAFE_INTEGER } },
      { usage: { input_tokens: 10, cache_write_tokens: 11 } },
      { usage: { prompt: "secret" } },
      { usage: JSON.parse('{"__proto__":"secret"}') },
    ]) {
      const trials = [solved, { ...solved, run_id: randomUUID(), ...change }];
      expect(() => summarize({ ...pilot, trials })).toThrow(/^Invalid local evaluation$/);
    }
  });

  it("accepts different harnesses, plans, point values, and sequences of requests", () => {
    const trials = Array.from({ length: 80 }, () => ({
      ...solved,
      run_id: randomUUID(),
      points: 2,
      activity: [submit, read, read],
    }));
    expect(
      summarize({ ...pilot, duration_seconds: 300, harness: "another-harness", trials }),
    ).toMatchObject({
      planned: 80,
      solved: 80,
      points: 160,
      http_requests: { measured: 80, subtotal: 240 },
    });
  });

  // Give each process its own bounded test, including under parallel builds.
  it.each(["valid", "extra argument", "oversized", "invalid", "missing"])(
    "rebuilds only a valid report and keeps diagnostics private (%s)",
    (scenario) => {
      const dir = mkdtempSync(join(tmpdir(), "report-"));
      const path = join(dir, "private-name.json");
      const cli = fileURLToPath(new URL("./report.ts", import.meta.url));
      try {
        const json = JSON.stringify(pilot);
        if (scenario !== "missing") {
          const content =
            scenario === "invalid"
              ? "private diagnostic"
              : scenario === "oversized"
                ? json + " ".repeat(1024 * 1024)
                : json;
          writeFileSync(path, content);
        }
        const args = scenario === "extra argument" ? [path, path] : [path];
        const result = spawnSync(process.execPath, [cli, ...args], {
          encoding: "utf8",
          timeout: 5000,
        });
        if (scenario === "valid") {
          expect(result.status).toBe(0);
          expect(result.stderr).toBe("");
          expect(JSON.parse(result.stdout)).toStrictEqual(summarize(pilot));
        } else {
          expect(result.status).toBe(1);
          expect(result.stdout).toBe("");
          expect(result.stderr).toBe("Invalid local evaluation\n");
        }
      } finally {
        rmSync(dir, { recursive: true, force: true });
      }
    },
  );
});
