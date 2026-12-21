import { randomBytes, randomUUID } from "node:crypto";
import { setTimeout as sleep } from "node:timers/promises";
import type { components } from "@ainigma/range-client";
import { afterEach, describe, expect, it, vi } from "vite-plus/test";
import type { StandaloneResult } from "./standalone.ts";
import { maxTimerMs } from "./execution-policy.ts";
import { agentSession } from "./lifecycle.ts";
import { runnerConcurrency, runRunnerService } from "./service.ts";

type Trial = components["schemas"]["AssignedTrial"];
const token = randomBytes(32).toString("hex");
const agentId = randomUUID();

function singleSlot(controller: AbortController) {
  return { token, signal: controller.signal, intervalMs: 1, concurrency: 1 };
}

function expiry(ms = 120_000) {
  return new Date(Date.now() + ms).toISOString();
}

function lease(lifetimeMs = 120_000) {
  const started = Date.now();
  return {
    lease_id: randomUUID(),
    agent_id: agentId,
    agent_key: "ra_" + randomBytes(32).toString("hex"),
    expires_at: expiry(lifetimeMs),
    trial: {
      evaluation_id: randomUUID(),
      run_id: randomUUID(),
      task_id: randomUUID(),
      task_key: "fixture-http",
      release_id: randomUUID(),
      started_at: new Date(started).toISOString(),
      deadline_at: new Date(started + 60_000).toISOString(),
      configuration: {
        provider: "chatgpt",
        model: "test-model",
        harness: "ainigma-acp-v2",
        repetitions: 1,
        timeout_seconds: 60,
      },
    },
  };
}

function result(trial: Trial): StandaloneResult {
  return {
    evaluation_id: trial.evaluation_id,
    run_id: trial.run_id,
    outcome: "completed",
    points: 100,
    solved: true,
  };
}

type Handler = (path: string, body: unknown, request: Request) => unknown;

function api(handler: Handler) {
  vi.stubGlobal("fetch", async (request: Request) => {
    const url = new URL(request.url);
    if (url.origin !== "http://127.0.0.1:55400") throw new Error("Unexpected API origin");
    if (request.headers.get("authorization") !== `Bearer ${token}`)
      throw new Error("Auth mismatch");
    const text = request.method === "POST" ? await request.text() : "";
    const body = text ? JSON.parse(text) : undefined;
    const reply = await handler(url.pathname, body, request);
    if (reply instanceof Response) return reply;
    return Response.json(reply);
  });
}

afterEach(() => {
  vi.useRealTimers();
  vi.unstubAllGlobals();
  vi.unstubAllEnvs();
});

describe("runner lease service", () => {
  it("uses the privileged loopback endpoint for both lease and trial keys", async () => {
    vi.stubEnv("RANGE_AGENT_API_PORT", "880");
    vi.stubEnv("RANGE_RUNNER_API_PORT", "880");
    const grant = lease();
    const controller = new AbortController();
    const requests: Request[] = [];
    vi.stubGlobal("fetch", async (request: Request) => {
      requests.push(request);
      switch (new URL(request.url).pathname) {
        case "/v1/runner/lease":
          return Response.json({ lease: grant });
        case "/v1/targets":
          return Response.json({ generation_id: randomUUID() });
        case "/v1/runner/release":
          return Response.json({ released: true });
        default:
          throw new Error("Unexpected request");
      }
    });
    await runRunnerService({
      ...singleSlot(controller),
      async run(key, trial, signal) {
        const { client, headers } = agentSession(key);
        await client.POST("/v1/targets", {
          headers,
          signal,
          body: { run_id: trial.run_id, request_id: randomUUID() },
        });
        return result(trial);
      },
      onResult: () => controller.abort(),
      onError: () => controller.abort(),
    });
    expect(requests.map((request) => [request.url, request.headers.get("authorization")])).toEqual([
      ["http://127.0.0.1:880/v1/runner/lease", `Bearer ${token}`],
      ["http://127.0.0.1:880/v1/targets", `Bearer ${grant.agent_key}`],
      ["http://127.0.0.1:880/v1/runner/release", `Bearer ${token}`],
    ]);
  });

  it.each(["881", "0880", "880@evil.test", "https://evil.test"])(
    "rejects an untrusted API port %s before sending either key",
    async (port) => {
      vi.stubEnv("RANGE_AGENT_API_PORT", port);
      vi.stubEnv("RANGE_RUNNER_API_PORT", port);
      const fetch = vi.fn();
      vi.stubGlobal("fetch", fetch);
      expect(() => agentSession(lease().agent_key)).toThrow("Invalid range API port");
      await expect(
        runRunnerService({
          token,
          signal: AbortSignal.abort(),
          intervalMs: 1,
          run: vi.fn(),
        }),
      ).rejects.toThrow("Invalid range API port");
      expect(fetch).not.toHaveBeenCalled();
    },
  );

  it("polls four slots by default with independent request IDs", async () => {
    vi.useFakeTimers({ fakeNodeBuiltins: true });
    const controller = new AbortController();
    const ids: (string | null)[] = [];
    api((_path, _body, request) => {
      ids.push(request.headers.get("x-runner-request-id"));
      return { lease: null };
    });
    const run = vi.fn();
    const running = runRunnerService({ token, signal: controller.signal, intervalMs: 1, run });
    await vi.advanceTimersByTimeAsync(0);
    controller.abort();
    await running;
    expect(ids).toHaveLength(4);
    expect(new Set(ids).size).toBe(4);
    expect(run).not.toHaveBeenCalled();
  });

  it("polls empty queues with fresh request IDs without running work", async () => {
    const controller = new AbortController();
    const ids: (string | null)[] = [];
    api((path, _body, request) => {
      if (path !== "/v1/runner/lease") throw new Error("Unexpected path " + path);
      ids.push(request.headers.get("x-runner-request-id"));
      if (ids.length === 3) controller.abort();
      return { lease: null };
    });
    const run = vi.fn(async () => result(lease().trial));
    const onError = vi.fn();
    await runRunnerService({ ...singleSlot(controller), run, onError });
    expect(new Set(ids).size).toBe(3);
    for (const id of ids) expect(id).toMatch(/^[a-f0-9-]{36}$/);
    expect(run).not.toHaveBeenCalled();
    expect(onError).not.toHaveBeenCalled();
  });

  it("renews one assigned trial beyond its original expiry and then releases it", async () => {
    const controller = new AbortController();
    const grant = lease(1_500);
    const calls: [string, unknown][] = [];
    api((path, body) => {
      calls.push([path, body]);
      if (path === "/v1/runner/lease") return { lease: grant };
      if (path === "/v1/runner/heartbeat") return { valid: true, expires_at: expiry() };
      if (path === "/v1/runner/release") return { released: true };
      throw new Error("Unexpected path " + path);
    });
    const run = vi.fn(async (_key: string, trial: Trial, signal: AbortSignal) => {
      await sleep(1_700, undefined, { signal });
      return result(trial);
    });
    const onResult = vi.fn(() => controller.abort());
    await runRunnerService({
      ...singleSlot(controller),
      heartbeatMs: 1_000,
      run,
      onResult,
      onError: () => controller.abort(),
    });
    expect(run).toHaveBeenCalledExactlyOnceWith(
      grant.agent_key,
      grant.trial,
      expect.any(AbortSignal),
    );
    expect(onResult).toHaveBeenCalledExactlyOnceWith(result(grant.trial));
    expect(calls).toEqual([
      ["/v1/runner/lease", undefined],
      ["/v1/runner/heartbeat", { lease_id: grant.lease_id }],
      ["/v1/runner/release", { lease_id: grant.lease_id }],
    ]);
  });

  it("renews a short replayed lease before the normal heartbeat and accepts a long renewal", async () => {
    vi.useFakeTimers({ fakeNodeBuiltins: true });
    const controller = new AbortController();
    const grant = lease(6_000);
    const heartbeats: unknown[] = [];
    api((path, body) => {
      if (path === "/v1/runner/lease") return { lease: grant };
      if (path === "/v1/runner/heartbeat") {
        heartbeats.push(body);
        return { valid: true, expires_at: expiry(7_200_000) };
      }
      if (path === "/v1/runner/release") {
        controller.abort();
        return { released: true };
      }
      throw new Error("Unexpected path " + path);
    });
    const onResult = vi.fn();
    const running = runRunnerService({
      ...singleSlot(controller),
      async run(_key, trial, signal) {
        await sleep(7_000, undefined, { signal });
        return result(trial);
      },
      onResult,
    });
    await vi.advanceTimersByTimeAsync(7_000);
    await running;
    expect(heartbeats).toEqual([{ lease_id: grant.lease_id }]);
    expect(onResult).toHaveBeenCalledExactlyOnceWith(result(grant.trial));
  });

  it("keeps the assignment active while a heartbeat waits for database storage to recover", async () => {
    vi.useFakeTimers({ fakeNodeBuiltins: true });
    const controller = new AbortController();
    const grant = lease(37_000);
    const started = Promise.withResolvers<AbortSignal>();
    const heartbeats: unknown[] = [];
    const released: unknown[] = [];
    api((path, body) => {
      if (path === "/v1/runner/lease") return { lease: grant };
      if (path === "/v1/runner/heartbeat") {
        heartbeats.push(body);
        if (heartbeats.length === 1)
          return Response.json({ error: "storage_full" }, { status: 507 });
        return { valid: true, expires_at: expiry() };
      }
      if (path === "/v1/runner/release") {
        released.push(body);
        controller.abort();
        return { released: true };
      }
      throw new Error("Unexpected path " + path);
    });
    const onResult = vi.fn();
    const onError = vi.fn();
    const running = runRunnerService({
      ...singleSlot(controller),
      async run(_key, trial, signal) {
        started.resolve(signal);
        await sleep(38_000, undefined, { signal });
        return result(trial);
      },
      onResult,
      onError,
    });
    const signal = await started.promise;
    await vi.advanceTimersByTimeAsync(30_000);
    expect(heartbeats).toEqual([{ lease_id: grant.lease_id }]);
    expect(signal.aborted).toBe(false);
    expect(released).toEqual([]);

    await vi.advanceTimersByTimeAsync(8_000);
    await running;
    expect(heartbeats).toEqual([{ lease_id: grant.lease_id }, { lease_id: grant.lease_id }]);
    expect(onResult).toHaveBeenCalledExactlyOnceWith(result(grant.trial));
    expect(onError).not.toHaveBeenCalled();
    expect(released).toEqual([{ lease_id: grant.lease_id }]);
  });

  it("keeps a confirmed result when a heartbeat observes closure during teardown", async () => {
    const controller = new AbortController();
    const grant = lease();
    const onResult = vi.fn();
    const onError = vi.fn();
    api((path) => {
      if (path === "/v1/runner/lease") return { lease: grant };
      if (path === "/v1/runner/heartbeat") return { valid: false, expires_at: null };
      if (path === "/v1/runner/release") {
        controller.abort();
        return { released: true };
      }
      throw new Error("Unexpected path " + path);
    });
    await runRunnerService({
      ...singleSlot(controller),
      heartbeatMs: 1_000,
      async run(_key, trial, signal) {
        const confirmed = result(trial);
        await new Promise<void>((resolve) =>
          signal.addEventListener("abort", () => resolve(), { once: true }),
        );
        return confirmed;
      },
      onResult,
      onError,
    });
    expect(onResult).toHaveBeenCalledExactlyOnceWith(result(grant.trial));
    expect(onError).not.toHaveBeenCalled();
  });

  it("bounds same-agent work, replaces a revoked slot and shuts down its peers independently", async () => {
    const controller = new AbortController();
    const revoked = lease();
    const peer = lease();
    const replacement = lease();
    const grants = [revoked, peer, replacement];
    const requestIds: (string | null)[] = [];
    const released: unknown[] = [];
    const started: [string, string][] = [];
    const replacementStarted = Promise.withResolvers<void>();
    let peerAborted = false;
    let active = 0;
    let peak = 0;
    let replacedAfterRelease = false;
    api((path, body, request) => {
      if (path === "/v1/runner/lease") {
        requestIds.push(request.headers.get("x-runner-request-id"));
        if (requestIds.length === 3) replacedAfterRelease = released.length === 1;
        return { lease: grants.shift() ?? null };
      }
      if (path === "/v1/runner/heartbeat")
        return (body as { lease_id: string }).lease_id === revoked.lease_id
          ? { valid: false, expires_at: null }
          : { valid: true, expires_at: expiry() };
      if (path === "/v1/runner/release") {
        released.push(body);
        return { released: true };
      }
      throw new Error("Unexpected path " + path);
    });

    const onError = vi.fn();
    const onResult = vi.fn(() => controller.abort());
    await runRunnerService({
      token,
      concurrency: 2,
      signal: controller.signal,
      intervalMs: 1,
      heartbeatMs: 1_000,
      async run(key, trial, signal) {
        started.push([key, trial.run_id]);
        peak = Math.max(peak, ++active);
        try {
          if (key === peer.agent_key) {
            await replacementStarted.promise;
            peerAborted = signal.aborted;
            return result(trial);
          }
          if (key === replacement.agent_key) replacementStarted.resolve();
          await sleep(4_000, undefined, { signal });
          throw new Error("Expected slot cancellation");
        } finally {
          active--;
        }
      },
      onError,
      onResult,
    });
    expect(peak).toBe(2);
    expect(active).toBe(0);
    expect(new Set(requestIds).size).toBe(3);
    expect(started).toEqual([revoked, peer, replacement].map((g) => [g.agent_key, g.trial.run_id]));
    expect(replacedAfterRelease).toBe(true);
    expect(peerAborted).toBe(false);
    expect(onError).toHaveBeenCalledOnce();
    expect(onResult).toHaveBeenCalledExactlyOnceWith(result(peer.trial));
    expect(released).toHaveLength(3);
    for (const { lease_id } of [revoked, peer, replacement])
      expect(released).toContainEqual({ lease_id });
  });

  it("aborts at the last confirmed expiry and drains a stalled heartbeat before release", async () => {
    const controller = new AbortController();
    const grant = lease(1_500);
    let heartbeatAborted = false;
    let drained = false;
    api(async (path, _body, request) => {
      if (path === "/v1/runner/lease") return { lease: grant };
      if (path === "/v1/runner/heartbeat") {
        try {
          await sleep(4_000, undefined, { signal: request.signal });
          return { valid: true, expires_at: expiry() };
        } finally {
          heartbeatAborted = request.signal.aborted;
        }
      }
      if (path === "/v1/runner/release") {
        drained = heartbeatAborted;
        controller.abort();
        return { released: true };
      }
      throw new Error("Unexpected path " + path);
    });
    const onResult = vi.fn();
    await runRunnerService({
      ...singleSlot(controller),
      heartbeatMs: 1_000,
      async run(_key, trial, signal) {
        await sleep(3_000, undefined, { signal });
        return result(trial);
      },
      onResult,
    });
    expect(drained).toBe(true);
    expect(onResult).not.toHaveBeenCalled();
  });

  it.each(["expired", "timer overflow", "shutdown"] as const)(
    "releases a grant without starting work after %s",
    async (reason) => {
      const controller = new AbortController();
      const grant = lease(
        reason === "expired" ? -100 : reason === "timer overflow" ? maxTimerMs + 60_000 : 120_000,
      );
      const released: unknown[] = [];
      api((path, body) => {
        if (path === "/v1/runner/lease") {
          if (reason === "shutdown") controller.abort();
          return { lease: grant };
        }
        if (path === "/v1/runner/release") {
          released.push(body);
          controller.abort();
          return { released: true };
        }
        throw new Error("Unexpected path " + path);
      });
      const run = vi.fn(async () => result(grant.trial));
      await runRunnerService({ ...singleSlot(controller), run });
      expect(run).not.toHaveBeenCalled();
      expect(released).toEqual([{ lease_id: grant.lease_id }]);
    },
  );

  it("replays uncertain claims and releases with their original identities", async () => {
    const controller = new AbortController();
    const grant = lease();
    const ids: (string | null)[] = [];
    const releases: unknown[] = [];
    api((path, body, request) => {
      if (path === "/v1/runner/lease") {
        ids.push(request.headers.get("x-runner-request-id"));
        if (ids.length === 1 || ids.length === 3) throw new TypeError("Lost response");
        return { lease: ids.length === 2 ? null : grant };
      }
      if (path === "/v1/runner/release") {
        releases.push(body);
        if (releases.length === 1) throw new TypeError("Lost response");
        return { released: true };
      }
      throw new Error("Unexpected path " + path);
    });
    const run = vi.fn(async () => result(grant.trial));
    const onError = vi.fn();
    await runRunnerService({
      ...singleSlot(controller),
      run,
      onResult: () => controller.abort(),
      onError,
    });
    expect(ids).toHaveLength(4);
    expect(ids[0]).toBe(ids[1]);
    expect(ids[2]).toBe(ids[3]);
    expect(ids[0]).not.toBe(ids[2]);
    expect(run).toHaveBeenCalledOnce();
    expect(releases).toEqual([{ lease_id: grant.lease_id }, { lease_id: grant.lease_id }]);
    expect(onError).not.toHaveBeenCalled();
  });

  it("reports a denied release even during shutdown", async () => {
    const controller = new AbortController();
    const grant = lease();
    const onError = vi.fn();
    api((path) => {
      if (path === "/v1/runner/lease") return { lease: grant };
      if (path === "/v1/runner/release")
        return Response.json({ error: "forbidden" }, { status: 403 });
      throw new Error("Unexpected path " + path);
    });
    await runRunnerService({
      ...singleSlot(controller),
      run: async () => result(grant.trial),
      onResult: () => controller.abort(),
      onError,
    });
    expect(onError).toHaveBeenCalledExactlyOnceWith("release");
  });

  it("bounds retries for uncertain responses and rejects grants missing the assignment", async () => {
    const controller = new AbortController();
    const ids: (string | null)[] = [];
    api((_path, _body, request) => {
      ids.push(request.headers.get("x-runner-request-id"));
      return { lease: { ...lease(), trial: undefined } };
    });
    const onError = vi.fn(() => controller.abort());
    const run = vi.fn(async () => result(lease().trial));
    await runRunnerService({ ...singleSlot(controller), run, onError });
    expect(ids).toHaveLength(3);
    expect(new Set(ids).size).toBe(1);
    expect(onError).toHaveBeenCalledOnce();
    expect(run).not.toHaveBeenCalled();
  });

  it("rejects invalid configuration before contacting the API", async () => {
    const signal = new AbortController().signal;
    const options = { token, signal, intervalMs: 1, run: async () => result(lease().trial) };
    await expect(runRunnerService({ ...options, token: "short" })).rejects.toThrow(
      "Invalid runner token",
    );
    await expect(runRunnerService({ ...options, intervalMs: 0 })).rejects.toThrow(
      "Invalid poll interval",
    );
    await expect(runRunnerService({ ...options, heartbeatMs: 10 })).rejects.toThrow(
      "Invalid heartbeat interval",
    );
    await expect(runRunnerService({ ...options, concurrency: 9 })).rejects.toThrow(
      "Invalid runner concurrency",
    );
    expect(runnerConcurrency()).toBe(4);
    expect(runnerConcurrency("1")).toBe(1);
    expect(runnerConcurrency("8")).toBe(8);
    for (const invalid of ["", "0", "09", "1.5", "2e0", " 2", "0x2", "-1", "9", Infinity, NaN])
      expect(() => runnerConcurrency(invalid)).toThrow("Invalid runner concurrency");
  });
});
