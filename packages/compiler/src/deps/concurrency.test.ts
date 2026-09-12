import { describe, expect, it } from "vite-plus/test";

import { mapWithConcurrency } from "./concurrency.ts";

describe("mapWithConcurrency", () => {
  it("caps simultaneous work while preserving input order", async () => {
    let active = 0;
    let peak = 0;
    const run = await mapWithConcurrency([1, 2, 3, 4, 5], 2, async (value) => {
      active += 1;
      peak = Math.max(peak, active);
      await new Promise<void>((resolve) => setTimeout(resolve, 1));
      active -= 1;
      return value * 2;
    });
    expect(peak).toBe(2);
    expect(run.results).toEqual([2, 4, 6, 8, 10]);
    expect(run.summary).toMatchObject({ concurrency: 2, itemCount: 5 });
  });

  it("reports each item starting and completing", async () => {
    const events: string[] = [];
    await mapWithConcurrency(
      ["first", "second"],
      1,
      async (value) => value,
      (event) => events.push(`${event.kind}:${event.value}`),
    );
    expect(events).toEqual([
      "work.started:first",
      "work.completed:first",
      "work.started:second",
      "work.completed:second",
    ]);
  });

  it("rejects an invalid limit", async () => {
    await expect(mapWithConcurrency([], 0, async (value: string) => value)).rejects.toThrow(
      "Concurrency must be a positive safe integer.",
    );
  });
});
