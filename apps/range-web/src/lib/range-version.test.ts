import { afterEach, describe, expect, it, vi } from "vite-plus/test";

import { parseVersionManifest, rangeVersion, watchRangeVersion } from "./range-version.ts";

const deployed = "1234567" + "a".repeat(33);
const latest = "1234567" + "b".repeat(33);
const checkedAt = 1_800_000_000;
const now = checkedAt * 1_000;
const manifest = { deployed, latest, checked_at: checkedAt };

describe("Range version status", () => {
  it("compares entire hashes even when the displayed prefix matches", () => {
    expect(rangeVersion(parseVersionManifest(manifest), now)).toEqual({
      commit: deployed,
      status: "outdated",
    });
    expect(rangeVersion(parseVersionManifest({ ...manifest, latest: deployed }), now)).toEqual({
      commit: deployed,
      status: "current",
    });
  });

  it("keeps the deployed hash when a comparison becomes stale", () => {
    const parsed = parseVersionManifest(manifest);
    expect(rangeVersion(parsed, now + 15 * 60_000 - 1).status).toBe("outdated");
    expect(rangeVersion(parsed, now + 15 * 60_000)).toEqual({
      commit: deployed,
      status: "unknown",
    });
    expect(rangeVersion(parsed, now - 61_000).status).toBe("unknown");
  });

  it("reports an unknown status when the deployed hash is unavailable", () => {
    expect(rangeVersion(parseVersionManifest({ ...manifest, deployed: null }), now)).toEqual({
      commit: null,
      status: "unknown",
    });
  });

  it("rejects malformed or incomplete version files", () => {
    for (const invalid of [
      null,
      {},
      { ...manifest, deployed: deployed.slice(0, 7) },
      { ...manifest, latest: latest.toUpperCase() },
      { ...manifest, checked_at: "1800000000" },
      { ...manifest, checked_at: checkedAt + 0.5 },
      { ...manifest, checked_at: Infinity },
    ]) {
      expect(parseVersionManifest(invalid)).toBeUndefined();
    }
  });
});

describe("Range version polling", () => {
  afterEach(() => {
    vi.useRealTimers();
    vi.unstubAllGlobals();
  });

  it("recovers from a missing file and stops polling after sign-out", async () => {
    vi.useFakeTimers();
    vi.setSystemTime(now);
    const fetchManifest = vi
      .fn()
      .mockResolvedValueOnce(new Response(null, { status: 404 }))
      .mockResolvedValueOnce(Response.json(manifest));
    vi.stubGlobal("fetch", fetchManifest);
    const show = vi.fn();
    const session = new AbortController();

    watchRangeVersion(session.signal, show);
    await vi.advanceTimersByTimeAsync(0);
    expect(show).toHaveBeenLastCalledWith({ commit: null, status: "unknown" });
    await vi.advanceTimersByTimeAsync(60_000);
    expect(show).toHaveBeenLastCalledWith({ commit: deployed, status: "outdated" });
    expect(fetchManifest).toHaveBeenLastCalledWith(
      "/range-version.json",
      expect.objectContaining({ credentials: "omit", cache: "no-store" }),
    );

    session.abort();
    await vi.advanceTimersByTimeAsync(120_000);
    expect(fetchManifest).toHaveBeenCalledTimes(2);
  });

  it("expires an observed status even while the next request is pending", async () => {
    vi.useFakeTimers();
    vi.setSystemTime(now + 14 * 60_000 + 30_000);
    const fetchManifest = vi
      .fn<typeof fetch>()
      .mockResolvedValueOnce(Response.json(manifest))
      .mockImplementationOnce(
        (_input, init) =>
          new Promise((_resolve, reject) => {
            const signal = init?.signal;
            signal?.addEventListener("abort", () => reject(signal.reason), { once: true });
          }),
      );
    vi.stubGlobal("fetch", fetchManifest);
    const show = vi.fn();
    const session = new AbortController();

    watchRangeVersion(session.signal, show);
    await vi.advanceTimersByTimeAsync(0);
    expect(show).toHaveBeenLastCalledWith({ commit: deployed, status: "outdated" });
    await vi.advanceTimersByTimeAsync(30_000);
    expect(show).toHaveBeenLastCalledWith({ commit: deployed, status: "unknown" });

    session.abort();
    expect(fetchManifest.mock.lastCall?.[1]?.signal?.aborted).toBe(true);
    await vi.advanceTimersByTimeAsync(120_000);
    expect(fetchManifest).toHaveBeenCalledTimes(2);
    expect(show).toHaveBeenLastCalledWith({ commit: deployed, status: "unknown" });
  });
});
