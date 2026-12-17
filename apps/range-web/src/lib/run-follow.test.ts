import { afterEach, beforeEach, describe, expect, it, vi } from "vite-plus/test";

import { followRun } from "./run-follow.ts";

describe("live run refresh", () => {
  beforeEach(() => vi.useFakeTimers());
  afterEach(() => vi.useRealTimers());

  it("waits for the current refresh before scheduling another", async () => {
    const lifetime = new AbortController();
    const first = Promise.withResolvers<"continue">();
    const refresh = vi.fn(() => first.promise);
    followRun(lifetime.signal, () => true, refresh);

    await vi.advanceTimersByTimeAsync(12_000);
    expect(refresh).toHaveBeenCalledTimes(1);
    first.resolve("continue");
    await vi.advanceTimersByTimeAsync(3_000);
    expect(refresh).toHaveBeenCalledTimes(2);
    lifetime.abort();
  });

  it("backs off after errors and stops when the run closes", async () => {
    const refresh = vi
      .fn<() => Promise<"retry" | "stop">>()
      .mockResolvedValueOnce("retry")
      .mockResolvedValueOnce("stop");
    followRun(new AbortController().signal, () => true, refresh);

    await vi.advanceTimersByTimeAsync(17_999);
    expect(refresh).toHaveBeenCalledTimes(1);
    await vi.advanceTimersByTimeAsync(30_001);
    expect(refresh).toHaveBeenCalledTimes(2);
  });

  it("backs off when activity was already unavailable on initial load", async () => {
    const refresh = vi.fn(async () => "stop" as const);
    followRun(new AbortController().signal, () => true, refresh, "retry");

    await vi.advanceTimersByTimeAsync(14_999);
    expect(refresh).not.toHaveBeenCalled();
    await vi.advanceTimersByTimeAsync(1);
    expect(refresh).toHaveBeenCalledOnce();
  });

  it("only refreshes visible runs and cancels pending refreshes on teardown", async () => {
    const lifetime = new AbortController();
    let visible = false;
    const refresh = vi.fn(async () => "continue" as const);
    followRun(lifetime.signal, () => visible, refresh);

    await vi.advanceTimersByTimeAsync(9_000);
    expect(refresh).not.toHaveBeenCalled();
    visible = true;
    await vi.advanceTimersByTimeAsync(3_000);
    expect(refresh).toHaveBeenCalledTimes(1);
    lifetime.abort();
    await vi.advanceTimersByTimeAsync(9_000);
    expect(refresh).toHaveBeenCalledTimes(1);
  });
});
