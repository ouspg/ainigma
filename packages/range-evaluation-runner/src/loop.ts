import { randomUUID } from "node:crypto";
import { setTimeout as sleep } from "node:timers/promises";

export interface ClaimLoopOptions<T> {
  /** Stable ID for the first claim when explicitly supplied by the operator. */
  readonly requestId?: string;
  /** Poll interval after an empty claim or a failed iteration. */
  readonly intervalMs: number;
  readonly signal: AbortSignal;
  readonly claim: (requestId: string, signal: AbortSignal) => Promise<T | null>;
  readonly onResult?: (result: T) => void;
  readonly onError?: (error: unknown) => void;
}

/**
 * Sequential claim daemon used when the console only queues trials. Each
 * iteration uses a fresh request ID except for an explicitly supplied first ID,
 * so a lost claim response is retried once and completed work is never replayed.
 */
export async function runClaimLoop<T>(options: ClaimLoopOptions<T>): Promise<void> {
  if (!Number.isSafeInteger(options.intervalMs) || options.intervalMs < 1)
    throw new Error("Invalid poll interval");
  let first = true;
  while (!options.signal.aborted) {
    const requestId = first && options.requestId !== undefined ? options.requestId : randomUUID();
    first = false;
    try {
      const result = await options.claim(requestId, options.signal);
      if (result !== null && result !== undefined) options.onResult?.(result);
    } catch (error) {
      if (options.signal.aborted) return;
      options.onError?.(error);
    }
    if (options.signal.aborted) return;
    await sleep(options.intervalMs, undefined, { signal: options.signal }).catch(() => undefined);
  }
}
