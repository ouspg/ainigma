import { randomUUID } from "node:crypto";
import { describe, expect, it } from "vite-plus/test";
import { runClaimLoop } from "./loop.ts";

describe("standalone claim loop", () => {
  it("claims sequentially, reuses only an explicit first ID and stops on abort", async () => {
    const controller = new AbortController();
    const first = randomUUID();
    const ids: string[] = [];
    const results: number[] = [];
    let calls = 0;
    await runClaimLoop({
      requestId: first,
      intervalMs: 1,
      signal: controller.signal,
      async claim(requestId) {
        ids.push(requestId);
        calls++;
        if (calls === 1) return 1;
        if (calls === 2) return null;
        controller.abort();
        return 2;
      },
      onResult: (result) => results.push(result),
    });
    expect(ids[0]).toBe(first);
    expect(new Set(ids).size).toBe(ids.length);
    expect(results).toEqual([1, 2]);
  });

  it("reports a failed iteration and continues with a fresh identity", async () => {
    const controller = new AbortController();
    const errors: unknown[] = [];
    const ids: string[] = [];
    let calls = 0;
    await runClaimLoop({
      intervalMs: 1,
      signal: controller.signal,
      async claim(requestId) {
        ids.push(requestId);
        calls++;
        if (calls === 1) throw new Error("transient");
        controller.abort();
        return null;
      },
      onError: (error) => errors.push(error),
    });
    expect(errors).toHaveLength(1);
    expect(ids).toHaveLength(2);
    expect(ids[0]).not.toBe(ids[1]);
  });
});
