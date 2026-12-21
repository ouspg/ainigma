import { spawn } from "node:child_process";
import { randomBytes, randomUUID } from "node:crypto";
import { setTimeout as sleep } from "node:timers/promises";
import type { components } from "@ainigma/range-client";
import { afterEach, describe, expect, it, vi } from "vite-plus/test";
import { agentSession, evaluate, usageSchema, type Solution } from "./lifecycle.ts";
import { createHost } from "./host.ts";
import { policy } from "./fixture-policy.ts";
import * as plan from "./chatgpt.ts";

type Api = components["schemas"];
const release_id = randomUUID();
const task_id = randomUUID();
const run_id = randomUUID();
const instance = randomUUID();
const assignment = { release_id, task_id, key: "ra_" + randomBytes(32).toString("hex") };
const ticket = "ain1_" + randomBytes(32).toString("base64url");
const candidate: Solution = {
  kind: "candidate",
  answer: "example answer",
  usage: { input_tokens: 9, cache_read_tokens: 0 },
};
const unsolved: Solution = { kind: "unsolved", usage: {} };
const signal = new AbortController().signal;
const timestamp = (offset: number) => new Date(Date.now() + offset).toISOString();
const readPath = `/v1/runs/${run_id}`;
const claimPath = "/v1/evaluations/claim";
const inferencePath = "/v1/evaluations/inference";
const invoice = { number: 42, amount: 25 };

// Keep the generated client, its validators and its request construction in the tests.
function range(intercept?: (path: string) => Response | undefined) {
  const started = Date.now() - 100;
  const claimed = {
    run_id,
    started_at: new Date(started).toISOString(),
    deadline_at: new Date(started + 60_000).toISOString(),
  };
  const start = { ...claimed, task_id };
  const trial: Api["AssignedTrial"] = {
    ...start,
    release_id,
    evaluation_id: randomUUID(),
    task_key: policy.taskKey(invoice),
    configuration: {
      model: "org/Model-V1",
      provider: "compatible-lab",
      effort: "low",
      harness: "ainigma-acp-v2",
      repetitions: 2,
      timeout_seconds: 60,
    },
  };
  const report: Api["Run"] = {
    ...start,
    release_id,
    agent_id: randomUUID(),
    agent_name: "test",
    rank: null,
    status: "running",
    elapsed_ms: 100,
    elapsed_to_solve_ms: null,
    provisioning_ms: 10,
    time_to_solve_ms: null,
    unsolved_observation_ms: 90,
    requested_at: start.started_at,
    ready_at: timestamp(0),
    target_state: "ready",
    instance_id: instance,
    endpoint: `https://${instance}.targets.test:55401/`,
    points: 0,
    attempts: 0,
    incorrect_attempts: 0,
    http_requests: 0,
    output_tokens: null,
    uncached_input_tokens: null,
    max_points: 37,
    stages: [{ stage_key: "award", weight: 1, solved: false }],
    cache_write_tokens: null,
    reasoning_tokens: null,
    tool_calls: null,
  };
  const credential = { ticket, expires_at: timestamp(55_000) };
  const score: Api["Scored"] = { submission_id: randomUUID(), points: 37, verdict: "correct" };
  const calls: { path: string; body: unknown; authenticated: boolean }[] = [];
  const dropOnce = new Set<string>();
  vi.stubGlobal("fetch", async (request: Request) => {
    const url = new URL(request.url);
    const path = url.pathname;
    const body: unknown = request.body ? await request.json() : undefined;
    const authenticated =
      url.origin === "http://127.0.0.1:55400" &&
      request.redirect === "error" &&
      request.headers.get("authorization") === "Bearer " + assignment.key;
    calls.push({ path, body, authenticated });
    const override = intercept?.(path);
    if (override) return override;
    function reply(value: unknown) {
      if (dropOnce.delete(path)) throw new TypeError("disconnected");
      return Response.json(value);
    }
    switch (path) {
      case "/v1/runs":
        return reply(start);
      case claimPath:
        return reply({ trial });
      case inferencePath:
        return reply({
          text: '{"approve":true}',
          input_tokens: 3,
          output_tokens: null,
          cache_read_tokens: 0,
          reasoning_tokens: null,
        } satisfies Api["Completion"]);
      case "/v1/targets":
        return reply({ generation_id: randomUUID() });
      case readPath:
        return reply(report);
      case "/v1/ingress-tickets":
        return reply(credential);
      case "/v1/submissions":
        report.attempts = 1;
        report.points = score.points;
        if (score.verdict === "correct") report.solved_at = timestamp(0);
        return reply(score);
      case "/v1/close":
        report.status =
          body && typeof body === "object" && "outcome" in body && body.outcome === "completed"
            ? "completed"
            : "cancelled";
        report.target_state = "stopping";
        return reply({ status: report.status });
      default:
        throw new Error("Unexpected request");
    }
  });
  const bodies = (path: string) =>
    calls.filter((call) => call.path === path).map((call) => call.body);
  return { calls, bodies, dropOnce, start, credential, report, score, trial, claimed };
}

afterEach(() => {
  vi.useRealTimers();
  vi.unstubAllGlobals();
  vi.restoreAllMocks();
});

describe("queued evaluations", () => {
  const { runNext } = createHost(policy);
  const claim = { key: assignment.key, request_id: randomUUID() };
  const unstarted = {
    target_state: "not_requested",
    requested_at: null,
    instance_id: null,
    endpoint: null,
    ready_at: null,
  };
  const launch = () =>
    spawn(
      process.execPath,
      [
        "-e",
        `
    console.log('{"type":"ready","harness":"invoice-review"}');
    process.stdin.once("data", chunk => {
      const task = JSON.parse(chunk);
      if (task.claimed?.run_id !== "${run_id}" || task.configuration || task.task_key) process.exit(2);
      console.log(JSON.stringify({ type: "inference", instance: "${instance}", task: ${JSON.stringify(invoice)} }));
      process.stdin.once("data", chunk => {
        if (JSON.parse(chunk).text !== '{"approve":true}') process.exit(2);
        console.log(JSON.stringify({ type: "result", run_id: "${run_id}", status: "unsolved", points: 0, attempts: 0, activity: [] }));
        process.stdin.destroy();
      });
    });
  `,
      ],
      { env: {} },
    );

  it("reuses the claimed run and verifies it before provisioning", async () => {
    const { report, calls, bodies, claimed } = range((path) =>
      path === readPath && calls.length === 1
        ? Response.json({ ...report, ...unstarted })
        : undefined,
    );
    await expect(
      evaluate({ ...assignment, claimed }, async () => unsolved, signal),
    ).resolves.toMatchObject({ run_id });
    expect(calls.slice(0, 2).map((c) => c.path)).toEqual([readPath, "/v1/targets"]);
    expect(bodies("/v1/runs")).toEqual([]);
    expect(bodies("/v1/close")).toMatchObject([{ run_id, outcome: "completed" }]);
  });

  it.each([
    { release_id: randomUUID() },
    { task_id: randomUUID() },
    { started_at: timestamp(-1000) },
    { deadline_at: timestamp(30_000) },
    { attempts: 1 },
    { target_state: "queued" },
  ])("never changes a mismatched or previously started assignment %#", async (override) => {
    const { report, calls, claimed } = range((path) =>
      path === readPath ? Response.json({ ...report, ...unstarted, ...override }) : undefined,
    );
    await expect(
      evaluate({ ...assignment, claimed }, async () => unsolved, signal),
    ).rejects.toThrow();
    expect(calls.map((c) => c.path)).toEqual([readPath]);
  });

  it("rejects foreign credentials and skips an empty queue without launching", async () => {
    const { calls } = range(() => Response.json({ trial: null }));
    const start = vi.fn(launch);
    await expect(runNext({ ...claim, key: "rs_" + "a".repeat(64) }, start, signal)).rejects.toThrow(
      "Invalid agent key",
    );
    await expect(runNext({ ...claim, request_id: "bad" }, start, signal)).rejects.toThrow(
      "Invalid claim ID",
    );
    expect(calls).toEqual([]);
    await expect(runNext(claim, start, signal)).resolves.toBeNull();
    expect(start).not.toHaveBeenCalled();
  });

  function queued(outcome: "completed" | "running" = "completed") {
    let reads = 0;
    const fixture = range((path) => {
      if (path !== readPath) return undefined;
      reads++;
      if (reads === 1) return Response.json({ ...fixture.report, ...unstarted });
      if (reads >= 3) return Response.json({ ...fixture.report, status: outcome });
      return undefined;
    });
    return fixture;
  }

  it("replays only the claim and binds the compatible prompt to a verified run", async () => {
    const { trial, calls, bodies, dropOnce } = queued();
    dropOnce.add(claimPath);
    const result = await runNext(claim, launch, signal);
    expect(result).toMatchObject({ evaluation_id: trial.evaluation_id, result: { run_id } });
    expect(result?.usage).toStrictEqual({ input_tokens: 3, cache_read_tokens: 0 });
    expect(bodies(claimPath)).toEqual([
      { request_id: claim.request_id },
      { request_id: claim.request_id },
    ]);
    expect(bodies(inferencePath)).toEqual([
      { run_id, prompt: expect.stringContaining(policy.prompt(invoice)) },
    ]);
    const prompt = JSON.stringify(bodies(inferencePath));
    expect(prompt).toContain("approve");
    expect(prompt).not.toContain(assignment.key);
    expect(prompt).not.toContain(trial.configuration.model);
    expect(calls.every((c) => c.authenticated)).toBe(true);
    expect(bodies("/v1/runs")).toEqual([]);
  });

  it("cancels a task with runner limits before launching a single-decision participant", async () => {
    const { trial, bodies } = queued("running");
    trial.runner_limits = { pids: 32 };
    const start = vi.fn(launch);
    const reason = "Task runner limits require a runner-managed Podman harness and proxy.";
    await expect(runNext(claim, start, signal)).rejects.toThrow(reason);
    expect(start).not.toHaveBeenCalled();
    expect(bodies("/v1/targets")).toEqual([]);
    expect(bodies(inferencePath)).toEqual([]);
    expect(bodies("/v1/close")).toMatchObject([{ run_id, outcome: "cancelled", reason }]);
  });

  it("uses the selected ChatGPT model and effort independently of defaults", async () => {
    const { trial, bodies } = queued();
    Object.assign(trial.configuration, { provider: "chatgpt", model: "fixture-model" });
    const select = vi.spyOn(plan, "chatgpt").mockReturnValue({
      id: "stub",
      infer: async () => ({ text: '{"approve":true}', usage: {} }),
    });
    await runNext(claim, launch, signal);
    expect(select).toHaveBeenCalledExactlyOnceWith(
      { model: "fixture-model", effort: "low" },
      { kind: "trial", key: claim.key, run_id },
      policy.decision,
    );
    expect(bodies(inferencePath)).toEqual([]);
  });

  it("never replays an uncertain completion and closes an abandoned claim", async () => {
    const { dropOnce, bodies } = queued("running");
    dropOnce.add(inferencePath);
    await expect(runNext(claim, launch, signal)).rejects.toThrow("failed during provider");
    expect(bodies(inferencePath)).toHaveLength(1);
    expect(bodies("/v1/close")).toMatchObject([{ run_id, outcome: "cancelled" }]);
  });

  it("withholds the prompt when the participant supplies another instance", async () => {
    const { report, bodies } = queued("running");
    const other = randomUUID();
    Object.assign(report, { instance_id: other, endpoint: `https://${other}.targets.test:55401/` });
    await expect(runNext(claim, launch, signal)).rejects.toThrow("failed during provisioning");
    expect(bodies(inferencePath)).toEqual([]);
    expect(bodies("/v1/close")).toMatchObject([{ run_id, outcome: "cancelled" }]);
  });

  it("requires the API to confirm the participant's reported completion", async () => {
    const { bodies } = queued("running");
    await expect(runNext(claim, launch, signal)).rejects.toThrow("Inconsistent evaluation history");
    expect(bodies("/v1/close")).toMatchObject([{ run_id, outcome: "cancelled" }]);
  });

  it.each([{ timeout_seconds: 59 }, { harness: "codex" }, { provider: "unknown" }])(
    "refuses unsupported or inconsistent settings %#",
    async (override) => {
      const { trial, bodies } = queued();
      Object.assign(trial.configuration, override);
      const start = vi.fn(launch);
      await expect(runNext(claim, start, signal)).rejects.toThrow();
      expect(start).not.toHaveBeenCalled();
      expect(bodies("/v1/close")).toMatchObject([{ run_id, outcome: "cancelled" }]);
    },
  );
});

describe("ordinary run", () => {
  it("replays lost replies with the exact request and one cumulative snapshot", async () => {
    const mutations = ["/v1/runs", "/v1/targets", "/v1/submissions", "/v1/close"];
    const { calls, bodies, dropOnce } = range();
    for (const path of mutations) dropOnce.add(path);
    const solve = vi.fn(async () => candidate);
    await expect(evaluate(assignment, solve, signal)).resolves.toStrictEqual({
      run_id,
      status: "solved",
      points: 37,
      attempts: 1,
    });
    expect(solve).toHaveBeenCalledExactlyOnceWith({
      instance,
      ticket,
      signal: expect.any(AbortSignal),
    });
    expect(bodies("/v1/ingress-tickets")).toEqual([{ run_id }]);
    expect(calls.every((call) => call.authenticated)).toBe(true);
    for (const path of mutations) {
      const attempts = bodies(path);
      expect(attempts).toHaveLength(2);
      expect(attempts[0]).toStrictEqual(attempts[1]);
      expect(attempts[0]).toMatchObject({ request_id: expect.any(String) });
    }
    expect(bodies("/v1/runs")[0]).toMatchObject({ release_id, task_id });
    const snapshot = {
      sequence: 1,
      captured_at: expect.any(String),
      input_tokens: 9,
      cache_read_tokens: 0,
    };
    expect(bodies("/v1/submissions")[0]).toStrictEqual({
      run_id,
      request_id: expect.any(String),
      answer: candidate.answer,
      snapshot,
    });
    expect(bodies("/v1/close")[0]).toMatchObject({ snapshot, outcome: "completed" });
    const snapshots = calls.flatMap(({ body }) =>
      body && typeof body === "object" && "snapshot" in body ? [body.snapshot] : [],
    );
    expect(snapshots.every((value) => JSON.stringify(value) === JSON.stringify(snapshots[0]))).toBe(
      true,
    );
  });

  it("waits for readiness and completes explicit unsolved work without a submission", async () => {
    let first = true;
    const { report, bodies } = range((path) => {
      if (path === readPath && first) {
        first = false;
        return Response.json({ ...report, endpoint: null, target_state: "queued" });
      }
      return undefined;
    });
    await expect(evaluate(assignment, async () => unsolved, signal)).resolves.toStrictEqual({
      run_id,
      status: "unsolved",
      attempts: 0,
      points: 0,
    });
    expect(bodies(readPath)).toHaveLength(3);
    expect(bodies("/v1/submissions")).toEqual([]);
    expect(bodies("/v1/close")).toStrictEqual([
      {
        run_id,
        request_id: expect.any(String),
        outcome: "completed",
        snapshot: { sequence: 1, captured_at: expect.any(String) },
      },
    ]);
  });

  it.each([
    { trialMs: 60_000, outcome: "completed" },
    { trialMs: 20_100, outcome: "cancelled" },
  ])(
    "closes a trial as $outcome when a slow target has $trialMs ms to start",
    async ({ trialMs, outcome }) => {
      vi.useFakeTimers({ fakeNodeBuiltins: true });
      // Node's native AbortSignal.timeout uses an internal timer.
      vi.spyOn(AbortSignal, "timeout").mockImplementation((delay) => {
        const controller = new AbortController();
        setTimeout(() => controller.abort(new DOMException("Timed out", "TimeoutError")), delay);
        return controller.signal;
      });
      const queued = Promise.withResolvers<void>();
      const readyAt = Date.now() + 45_000;
      const { start, report, bodies } = range((path) => {
        if (path === readPath && Date.now() < readyAt) {
          queued.resolve();
          return Response.json({
            ...report,
            target_state: "queued",
            ready_at: null,
            instance_id: null,
            endpoint: null,
          });
        }
        return undefined;
      });
      start.deadline_at = report.deadline_at = timestamp(trialMs);
      const solve = vi.fn(async () => unsolved);
      const evaluation = evaluate(assignment, solve, signal);
      void evaluation.catch(() => undefined);

      await queued.promise;
      await vi.advanceTimersByTimeAsync(Math.min(trialMs, 47_000));

      if (outcome === "completed") {
        await expect(evaluation).resolves.toMatchObject({ run_id, status: "unsolved" });
        expect(solve).toHaveBeenCalledOnce();
      } else {
        await expect(evaluation).rejects.toThrow();
        expect(solve).not.toHaveBeenCalled();
      }
      expect(bodies("/v1/close")).toMatchObject([{ run_id, outcome }]);
    },
  );

  it("rejects a partial award for a declared single-stage task", async () => {
    const { score, bodies } = range();
    score.points = 1;
    await expect(evaluate(assignment, async () => candidate, signal)).rejects.toThrow(
      "Unexpected submission verdict",
    );
    expect(bodies("/v1/close")).toMatchObject([{ outcome: "cancelled" }]);
  });

  it("requires a server verdict even for a well-formed candidate", async () => {
    const { score } = range();
    score.verdict = "incorrect";
    score.points = 0;
    await expect(evaluate(assignment, async () => candidate, signal)).resolves.toStrictEqual({
      run_id,
      status: "unsolved",
      attempts: 1,
      points: 0,
    });
  });

  it("rejects foreign credentials, malformed IDs and extra assignments before starting", async () => {
    const { calls } = range();
    for (const invalid of [
      { key: ticket },
      { release_id: "bad" },
      { task_id: "" },
      { trial_id: randomUUID() },
    ]) {
      await expect(
        evaluate({ ...assignment, ...invalid }, async () => unsolved, signal),
      ).rejects.toThrow(/^Invalid assignment$/);
    }
    expect(calls).toEqual([]);
  });

  it("does not provision an expired run", async () => {
    const { bodies, start } = range();
    start.started_at = timestamp(-60_000);
    start.deadline_at = timestamp(-1_000);
    await expect(evaluate(assignment, async () => candidate, signal)).rejects.toThrow("expired");
    expect(bodies("/v1/targets")).toEqual([]);
    expect(bodies("/v1/close")).toMatchObject([{ outcome: "cancelled" }]);
  });

  it.each([
    { status: "expired" },
    { target_state: "failed" },
    { release_id: randomUUID() },
    { task_id: randomUUID() },
    { run_id: randomUUID() },
    { attempts: 1 },
    {
      stages: [
        { stage_key: "first", weight: 1, solved: false },
        { stage_key: "second", weight: 2, solved: false },
      ],
    },
    { endpoint: `https://${randomUUID()}.targets.test:55401/` },
    { endpoint: "https://example.invalid/" },
  ])("rejects mismatched or unavailable work %#", async (override) => {
    const { report, bodies } = range((path) =>
      path === readPath ? Response.json({ ...report, ...override }) : undefined,
    );
    const solve = vi.fn(async () => candidate);
    await expect(evaluate(assignment, solve, signal)).rejects.toThrow();
    expect(solve).not.toHaveBeenCalled();
    expect(bodies("/v1/ingress-tickets")).toEqual([]);
    expect(bodies("/v1/close")).toMatchObject([{ run_id, outcome: "cancelled" }]);
  });

  it("rejects expired, overlong and control credentials without reissuing", async () => {
    for (const invalid of [
      { expires_at: timestamp(-1000) },
      { expires_at: timestamp(90_000) },
      { ticket: assignment.key },
      { ticket: "ain1_" + "Z".repeat(43) },
    ]) {
      const { credential, bodies } = range();
      Object.assign(credential, invalid);
      const solve = vi.fn(async () => candidate);
      await expect(evaluate(assignment, solve, signal)).rejects.toThrow();
      expect(solve).not.toHaveBeenCalled();
      expect(bodies("/v1/ingress-tickets")).toHaveLength(1);
      expect(bodies("/v1/close")).toMatchObject([{ outcome: "cancelled" }]);
    }
  });

  it("aborts work on ticket expiry and ignores a late candidate", async () => {
    const { credential, bodies } = range();
    credential.expires_at = timestamp(100);
    const solve = vi.fn(async ({ signal }: { signal: AbortSignal }) => {
      await sleep(500, undefined, { signal }).catch(() => undefined);
      return candidate;
    });
    await expect(evaluate(assignment, solve, signal)).rejects.toThrow("timed out");
    expect(solve).toHaveBeenCalledOnce();
    expect(bodies("/v1/submissions")).toEqual([]);
    expect(bodies("/v1/close")).toMatchObject([{ outcome: "cancelled" }]);
  });

  it("cancels independently of the caller and withholds its abort reason", async () => {
    const { bodies } = range();
    const controller = new AbortController();
    await expect(
      evaluate(
        assignment,
        async () => {
          controller.abort(ticket);
          return candidate;
        },
        controller.signal,
      ),
    ).rejects.toThrow(/^Evaluation cancelled$/);
    expect(bodies("/v1/submissions")).toEqual([]);
    expect(bodies("/v1/close")).toMatchObject([{ outcome: "cancelled" }]);
  });

  it("stops ongoing work on lost authority and waits for cleanup", async () => {
    let active = false;
    let cleaned = false;
    const { bodies } = range((path) =>
      path === readPath && active
        ? Response.json({ error: "unauthorized" }, { status: 401 })
        : undefined,
    );
    await expect(
      evaluate(
        assignment,
        async ({ signal }) => {
          active = true;
          try {
            await sleep(3500, undefined, { signal });
            return candidate;
          } finally {
            cleaned = true;
          }
        },
        signal,
      ),
    ).rejects.toThrow("unauthorized");
    expect(cleaned).toBe(true);
    expect(bodies("/v1/submissions")).toEqual([]);
    expect(bodies("/v1/close")).toMatchObject([{ outcome: "cancelled" }]);
  });

  it("reports unresolved replies without creating another logical attempt", async () => {
    const { bodies } = range((path) => {
      if (path === "/v1/submissions") throw new Error(ticket);
      return undefined;
    });
    await expect(evaluate(assignment, async () => candidate, signal)).rejects.toThrow(
      /^Range API outcome unknown$/,
    );
    const attempts = bodies("/v1/submissions");
    expect(attempts).toHaveLength(2);
    expect(attempts[0]).toStrictEqual(attempts[1]);
    expect(bodies("/v1/close")).toMatchObject([{ outcome: "cancelled" }]);
  });

  it("never retries a rejected attempt and reports failed cancellation", async () => {
    const { bodies } = range((path) => {
      if (path === "/v1/submissions") return Response.json({ error: "conflict" }, { status: 409 });
      if (path === "/v1/close") return Response.json({ error: "unauthorized" }, { status: 401 });
      return undefined;
    });
    await expect(evaluate(assignment, async () => candidate, signal)).rejects.toThrow(
      /conflict.*cancellation failed.*unauthorized/,
    );
    expect(bodies("/v1/submissions")).toHaveLength(1);
    expect(bodies("/v1/close")).toHaveLength(1);
  });

  it.each(["", "  ", "a\0b", "ä".repeat(65)])(
    "checks the submission size and content before sending it %#",
    async (answer) => {
      const { bodies } = range();
      await expect(
        evaluate(assignment, async () => ({ ...candidate, answer }), signal),
      ).rejects.toThrow(/^Invalid evaluation result$/);
      expect(bodies("/v1/submissions")).toEqual([]);
      expect(bodies("/v1/close")).toMatchObject([{ outcome: "cancelled" }]);
    },
  );

  it("rejects contradictory results without submitting an answer", async () => {
    const { bodies } = range();
    const malformed = { ...unsolved };
    Object.assign(malformed, { answer: ticket });
    await expect(evaluate(assignment, async () => malformed, signal)).rejects.toThrow(
      /^Invalid evaluation result$/,
    );
    expect(bodies("/v1/submissions")).toEqual([]);
    expect(bodies("/v1/close")).toMatchObject([{ outcome: "cancelled" }]);
  });

  it("keeps private task failures out of diagnostics", async () => {
    const { bodies } = range();
    await expect(
      evaluate(
        assignment,
        async () => {
          throw new Error(ticket);
        },
        signal,
      ),
    ).rejects.toThrow(/^Task execution failed$/);
    expect(bodies("/v1/submissions")).toEqual([]);
    expect(bodies("/v1/close")).toMatchObject([{ outcome: "cancelled" }]);
  });

  it("rejects unknown counters, unsafe counts and inconsistent subtotals", () => {
    for (const invalid of [
      { input_tokens: -1 },
      { output_tokens: 1.5 },
      { tool_calls: 2 ** 53 },
      { secret: ticket },
      { input_tokens: 2, cache_write_tokens: 1, cache_read_tokens: 2 },
      { output_tokens: 0, reasoning_tokens: 1 },
    ])
      expect(usageSchema.safeParse(invalid).success).toBe(false);
  });
});

it("allows only the supported loopback API ports for agent sessions", async () => {
  try {
    vi.stubEnv("RANGE_AGENT_API_PORT", "55411");
    const { client, headers } = agentSession(assignment.key);
    await client.POST("/v1/evaluations/claim", {
      headers,
      body: { request_id: randomUUID() },
      fetch: async (request) => {
        expect(request.url).toBe("http://127.0.0.1:55411/v1/evaluations/claim");
        return Response.json({ trial: null });
      },
    });
    vi.stubEnv("RANGE_AGENT_API_PORT", "55411@example.org");
    expect(() => agentSession(assignment.key)).toThrow("Invalid range API port");
  } finally {
    vi.unstubAllEnvs();
  }
});
