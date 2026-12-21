import { randomUUID } from "node:crypto";
import { setTimeout as sleep } from "node:timers/promises";
import type { components } from "@ainigma/range-client";
import { z } from "zod";
import { maxTimerMs } from "./execution-policy.ts";
import {
  agentKeySchema,
  loopbackClient,
  remainingMs,
  request,
  storageRetryMs,
  TransientRequestError,
} from "./lifecycle.ts";
import type { StandaloneResult } from "./standalone.ts";

type Lease = components["schemas"]["RunnerLeaseGrant"];
const tokenSchema = z.string().regex(/^[0-9a-f]{64}$/);
const heartbeatRequestMs = 8_000;
const minHeartbeatMs = 1_000;
export const maxRunnerConcurrency = 8;

export function runnerConcurrency(value: string | number = 4): number {
  const count = Number(value);
  if (
    !Number.isSafeInteger(count) ||
    count < 1 ||
    count > maxRunnerConcurrency ||
    String(count) !== String(value)
  )
    throw new Error("Invalid runner concurrency");
  return count;
}

export interface RunnerServiceOptions {
  readonly token: string;
  readonly signal: AbortSignal;
  readonly intervalMs: number;
  readonly concurrency?: number;
  /** Execute the already claimed assignment using only this lease's agent key. */
  readonly run: (
    agentKey: string,
    trial: Lease["trial"],
    signal: AbortSignal,
  ) => Promise<StandaloneResult>;
  readonly onResult?: (result: StandaloneResult) => void;
  readonly onError?: (stage: "iteration" | "release") => void;
  readonly heartbeatMs?: number;
}

function runnerClient(token: string) {
  if (!tokenSchema.safeParse(token).success) throw new Error("Invalid runner token");
  return {
    client: loopbackClient(process.env["RANGE_RUNNER_API_PORT"]),
    headers: { Authorization: `Bearer ${token}` },
  };
}

export async function runRunnerService(options: RunnerServiceOptions): Promise<void> {
  const concurrency = runnerConcurrency(options.concurrency);
  if (
    !Number.isSafeInteger(options.intervalMs) ||
    options.intervalMs < 1 ||
    options.intervalMs > maxTimerMs
  )
    throw new Error("Invalid poll interval");
  const heartbeatMs = options.heartbeatMs ?? 30_000;
  if (
    !Number.isSafeInteger(heartbeatMs) ||
    heartbeatMs < minHeartbeatMs ||
    heartbeatMs > maxTimerMs
  )
    throw new Error("Invalid heartbeat interval");
  const { client, headers } = runnerClient(options.token);
  const { signal } = options;

  async function runLease(lease: Lease) {
    const key = agentKeySchema.parse(lease.agent_key);
    const stop = new AbortController();
    const active = AbortSignal.any([signal, stop.signal]);
    let expires = Date.parse(lease.expires_at);
    let expiryTimer: NodeJS.Timeout | undefined;
    function armExpiry() {
      // A stalled heartbeat cannot keep the trial alive past the last confirmed expiry.
      expiryTimer = setTimeout(() => stop.abort(), remainingMs(expires));
    }

    async function renew() {
      let delay = heartbeatMs;
      while (!active.aborted) {
        try {
          // A replayed grant can have less than one heartbeat interval left.
          // Reserve time for the request without polling faster than once per second.
          const remaining = remainingMs(expires);
          const reserve = Math.min(heartbeatRequestMs, Math.floor(remaining / 2));
          const wait = Math.min(delay, Math.max(minHeartbeatMs, remaining - reserve));
          await sleep(wait, undefined, { signal: active });
          if (Date.now() >= expires) return stop.abort();
          const reply = await request(
            active,
            () =>
              client.POST("/v1/runner/heartbeat", {
                headers,
                signal: AbortSignal.any([active, AbortSignal.timeout(heartbeatRequestMs)]),
                body: { lease_id: lease.lease_id },
              }),
            false,
          );
          if (active.aborted) return;
          if (!reply.valid || reply.expires_at === null || Date.now() >= expires)
            return stop.abort();
          clearTimeout(expiryTimer);
          expires = Date.parse(reply.expires_at);
          armExpiry();
          delay = heartbeatMs;
        } catch (error) {
          if (active.aborted) return;
          // A transport failure leaves the existing expiry in force. A denial is final.
          if (!(error instanceof TransientRequestError)) return stop.abort();
          // Don't miss the remaining lease window after storage recovers.
          if (error.code === "storage_full") delay = Math.min(storageRetryMs, heartbeatMs);
        }
      }
    }

    active.throwIfAborted();
    armExpiry();
    const renewing = renew();
    try {
      // Execution verifies completion against the final report. A heartbeat
      // can observe that closure before local teardown finishes.
      return await options.run(key, lease.trial, active);
    } finally {
      stop.abort();
      clearTimeout(expiryTimer);
      await renewing;
    }
  }

  async function release(lease_id: string) {
    // Cleanup has a separate time budget even when the host is shutting down.
    const cleanup = AbortSignal.timeout(16_000);
    const released = await request(
      cleanup,
      () =>
        client.POST("/v1/runner/release", {
          headers,
          signal: AbortSignal.any([cleanup, AbortSignal.timeout(5_000)]),
          body: { lease_id },
        }),
      [500, 500],
    ).catch(() => undefined);
    // The database will still revoke the key at expiry if all release attempts fail.
    if (released?.released) return true;
    options.onError?.("release");
    return false;
  }

  async function slot() {
    while (!signal.aborted) {
      try {
        const requestId = randomUUID();
        // Let an in-flight claim finish on shutdown so its grant can still be released.
        // Each bounded retry asks for the same assignment, even after a timeout.
        const { lease } = await request(
          signal,
          () =>
            client.POST("/v1/runner/lease", {
              headers,
              params: { header: { "x-runner-request-id": requestId } },
              signal: AbortSignal.timeout(8_000),
            }),
          [250, 500],
        );
        if (lease) {
          let released: boolean;
          try {
            const result = await runLease(lease);
            options.onResult?.(result);
          } finally {
            released = await release(lease.lease_id);
          }
          if (released) continue;
        }
      } catch {
        if (signal.aborted) return;
        options.onError?.("iteration");
      }
      await sleep(options.intervalMs, undefined, { signal }).catch(() => undefined);
    }
  }

  await Promise.all(Array.from({ length: concurrency }, slot));
}
