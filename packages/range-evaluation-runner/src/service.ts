import { setTimeout as sleep } from "node:timers/promises";
import { createRangeClient } from "@ainigma/range-client";
import { z } from "zod";
import { request } from "./lifecycle.ts";
import type { StandaloneResult } from "./standalone.ts";

const tokenSchema = z.string().regex(/^[0-9a-f]{64}$/);
const leaseGrantSchema = z
  .strictObject({
    lease_id: z.uuid().lowercase(),
    agent_id: z.uuid().lowercase(),
    agent_key: z.string().regex(/^ra_[0-9a-f]{64}$/),
    expires_at: z.iso.datetime({ offset: true }),
  })
  .readonly();
const leaseResponseSchema = z.strictObject({ lease: leaseGrantSchema.nullable() }).readonly();
const heartbeatSchema = z
  .strictObject({
    valid: z.boolean(),
    expires_at: z.iso.datetime({ offset: true }).nullable(),
  })
  .readonly();
const releaseSchema = z.strictObject({ released: z.boolean() }).readonly();

export interface RunnerServiceOptions {
  readonly token: string;
  readonly signal: AbortSignal;
  readonly intervalMs: number;
  /** Claim and run one trial using the leased agent key. */
  readonly run: (agentKey: string, signal: AbortSignal) => Promise<StandaloneResult | null>;
  readonly onResult?: (result: StandaloneResult) => void;
  readonly onError?: () => void;
  readonly heartbeatMs?: number;
}

function runnerClient(token: string) {
  if (!tokenSchema.safeParse(token).success) throw new Error("Invalid runner token");
  const port =
    process.env["RANGE_RUNNER_API_PORT"] ?? process.env["RANGE_AGENT_API_PORT"] ?? "55400";
  if (port !== "55400" && port !== "55411") throw new Error("Invalid range API port");
  return {
    client: createRangeClient("http://127.0.0.1:" + port),
    headers: { Authorization: `Bearer ${token}` },
  };
}

export async function runRunnerService(options: RunnerServiceOptions): Promise<void> {
  if (!Number.isSafeInteger(options.intervalMs) || options.intervalMs < 1)
    throw new Error("Invalid poll interval");
  const heartbeatMs = options.heartbeatMs ?? 30_000;
  if (!Number.isSafeInteger(heartbeatMs) || heartbeatMs < 1_000 || heartbeatMs >= 120_000)
    throw new Error("Invalid heartbeat interval");
  const session = runnerClient(options.token);
  const { client, headers } = session;
  const signal = options.signal;

  while (!signal.aborted) {
    let lease: z.output<typeof leaseGrantSchema> | null;
    try {
      const call = AbortSignal.any([signal, AbortSignal.timeout(8_000)]);
      const reply = leaseResponseSchema.parse(
        await request(
          call,
          () => client.POST("/v1/runner/lease", { headers, signal: call }),
          false,
        ),
      );
      lease = reply.lease;
    } catch {
      if (signal.aborted) return;
      options.onError?.();
      await sleep(options.intervalMs, undefined, { signal }).catch(() => undefined);
      continue;
    }
    if (!lease) {
      await sleep(options.intervalMs, undefined, { signal }).catch(() => undefined);
      continue;
    }
    if (Date.parse(lease.expires_at) <= Date.now()) {
      await sleep(options.intervalMs, undefined, { signal }).catch(() => undefined);
      continue;
    }

    const leaseController = new AbortController();
    const active = AbortSignal.any([signal, leaseController.signal]);
    let beating = false;
    const heartbeat = setInterval(() => {
      if (beating || active.aborted) return;
      beating = true;
      const beat = AbortSignal.timeout(8_000);
      void request(
        beat,
        () =>
          client.POST("/v1/runner/heartbeat", {
            headers,
            signal: beat,
            body: { lease_id: lease.lease_id },
          }),
        false,
      )
        .then((reply) => {
          const parsed = heartbeatSchema.safeParse(reply);
          if (parsed.success && !parsed.data.valid) leaseController.abort();
        })
        .catch(() => undefined)
        .finally(() => {
          beating = false;
        });
    }, heartbeatMs);
    let result: StandaloneResult | null = null;
    try {
      result = await options.run(lease.agent_key, active);
      if (result) options.onResult?.(result);
    } catch {
      if (!signal.aborted) options.onError?.();
    } finally {
      clearInterval(heartbeat);
      for (let attempt = 0; attempt < 3; attempt++) {
        try {
          const release = AbortSignal.timeout(5_000);
          const released = releaseSchema.parse(
            await request(
              release,
              () =>
                client.POST("/v1/runner/release", {
                  headers,
                  signal: release,
                  body: { lease_id: lease.lease_id },
                }),
              false,
            ),
          );
          if (released.released) break;
        } catch {
          if (attempt < 2) await sleep(500).catch(() => undefined);
        }
      }
    }
    if (result === null)
      await sleep(options.intervalMs, undefined, { signal }).catch(() => undefined);
  }
}
