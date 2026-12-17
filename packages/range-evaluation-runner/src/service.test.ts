import { randomBytes, randomUUID } from "node:crypto";
import { afterEach, describe, expect, it, vi } from "vite-plus/test";
import type { StandaloneResult } from "./standalone.ts";
import { runRunnerService } from "./service.ts";

const token = randomBytes(32).toString("hex");
const agentKey = "ra_" + randomBytes(32).toString("hex");
const leaseId = randomUUID();
const agentId = randomUUID();
const result: StandaloneResult = {
  evaluation_id: randomUUID(),
  run_id: randomUUID(),
  outcome: "completed",
  points: 100,
  solved: true,
};

function expiry(ms = 120_000) {
  return new Date(Date.now() + ms).toISOString();
}

function lease() {
  return { lease_id: leaseId, agent_id: agentId, agent_key: agentKey, expires_at: expiry() };
}

type Handler = (path: string, body: unknown) => unknown;

function api(handler: Handler) {
  vi.stubGlobal("fetch", async (request: Request) => {
    const url = new URL(request.url);
    if (url.origin !== "http://127.0.0.1:55400") throw new Error("Unexpected API origin");
    if (request.headers.get("authorization") !== `Bearer ${token}`)
      throw new Error("Auth mismatch");
    const text = request.method === "POST" ? await request.text() : "";
    const body = text ? JSON.parse(text) : undefined;
    const reply = await handler(url.pathname, body);
    if (reply instanceof Response) return reply;
    return Response.json(reply);
  });
}

afterEach(() => vi.unstubAllGlobals());

describe("runner lease service", () => {
  it("polls empty queues without reporting errors or running work", async () => {
    const controller = new AbortController();
    let leases = 0;
    api((path) => {
      if (path !== "/v1/runner/lease") throw new Error("Unexpected path " + path);
      leases++;
      if (leases === 3) controller.abort();
      return { lease: null };
    });
    const run = vi.fn(async () => result);
    const onError = vi.fn();
    await runRunnerService({
      token,
      signal: controller.signal,
      intervalMs: 1,
      run,
      onError,
    });
    expect(leases).toBe(3);
    expect(run).not.toHaveBeenCalled();
    expect(onError).not.toHaveBeenCalled();
  });

  it("runs one leased trial, renews the lease while working and releases it", async () => {
    const controller = new AbortController();
    const calls: string[] = [];
    let leases = 0;
    let heartbeats = 0;
    let released = false;
    api((path, body) => {
      calls.push(path);
      if (path === "/v1/runner/lease") {
        leases++;
        return { lease: leases === 1 ? lease() : null };
      }
      if (path === "/v1/runner/heartbeat") {
        expect(body).toEqual({ lease_id: leaseId });
        heartbeats++;
        return { valid: true, expires_at: expiry() };
      }
      if (path === "/v1/runner/release") {
        expect(body).toEqual({ lease_id: leaseId });
        released = true;
        return { released: true };
      }
      throw new Error("Unexpected path " + path);
    });
    const run = vi.fn(async (_key: string, signal: AbortSignal) => {
      expect(signal.aborted).toBe(false);
      await new Promise((resolve) => setTimeout(resolve, 1_150));
      return result;
    });
    const onResult = vi.fn((_value: StandaloneResult) => controller.abort());
    await runRunnerService({
      token,
      signal: controller.signal,
      intervalMs: 1,
      heartbeatMs: 1_000,
      run,
      onResult,
    });
    expect(run).toHaveBeenCalledExactlyOnceWith(agentKey, expect.any(AbortSignal));
    expect(heartbeats).toBeGreaterThanOrEqual(1);
    expect(released).toBe(true);
    expect(onResult).toHaveBeenCalledExactlyOnceWith(result);
    expect(calls.indexOf("/v1/runner/heartbeat")).toBeLessThan(calls.indexOf("/v1/runner/release"));
  }, 5_000);

  it("aborts an active run when the lease becomes invalid and still releases it", async () => {
    const controller = new AbortController();
    let aborted = false;
    let released = false;
    api((path) => {
      if (path === "/v1/runner/lease") return { lease: lease() };
      if (path === "/v1/runner/heartbeat") return { valid: false, expires_at: null };
      if (path === "/v1/runner/release") {
        released = true;
        return { released: true };
      }
      throw new Error("Unexpected path " + path);
    });
    const run = vi.fn(async (_key: string, signal: AbortSignal) => {
      return new Promise<StandaloneResult | null>((resolve) => {
        signal.addEventListener(
          "abort",
          () => {
            aborted = true;
            controller.abort();
            resolve(null);
          },
          { once: true },
        );
      });
    });
    await runRunnerService({
      token,
      signal: controller.signal,
      intervalMs: 1,
      heartbeatMs: 1_000,
      run,
    });
    expect(aborted).toBe(true);
    expect(released).toBe(true);
  }, 5_000);

  it("reports transient lease failures and backs off until aborted", async () => {
    const controller = new AbortController();
    let calls = 0;
    api(() => {
      calls++;
      return new Response(JSON.stringify({ error: "unavailable" }), {
        status: 503,
        headers: { "content-type": "application/json", "retry-after": "2" },
      });
    });
    const onError = vi.fn(() => {
      if (onError.mock.calls.length === 2) controller.abort();
    });
    await runRunnerService({
      token,
      signal: controller.signal,
      intervalMs: 1,
      run: vi.fn(async () => result),
      onError,
    });
    expect(calls).toBeGreaterThanOrEqual(2);
    expect(onError).toHaveBeenCalledTimes(2);
  });

  it("rejects invalid configuration before contacting the API", async () => {
    const signal = new AbortController().signal;
    await expect(
      runRunnerService({ token: "short", signal, intervalMs: 1, run: async () => null }),
    ).rejects.toThrow("Invalid runner token");
    await expect(
      runRunnerService({ token, signal, intervalMs: 0, run: async () => null }),
    ).rejects.toThrow("Invalid poll interval");
    await expect(
      runRunnerService({
        token,
        signal,
        intervalMs: 1,
        heartbeatMs: 10,
        run: async () => null,
      }),
    ).rejects.toThrow("Invalid heartbeat interval");
  });
});
