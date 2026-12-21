import { describe, expect, it } from "vite-plus/test";

import { count, duration, hitRate, parseRoute } from "./format.ts";

const id = "515f7fe2-6752-4dcc-a749-facb4b1f7123";

describe("operator deep links", () => {
  it("opens the scoreboard by default and from its current and legacy links", () => {
    for (const hash of ["", "#scoreboard", "#overview"]) {
      expect(parseRoute(hash)).toEqual({ view: "scoreboard" });
    }
  });

  it("preserves deep links to other views and records", () => {
    expect(parseRoute(`#scoreboard/${id}`)).toEqual({ view: "scoreboard", id });
    expect(parseRoute("#evaluations")).toEqual({ view: "evaluations" });
    expect(parseRoute(`#evaluations/${id}`)).toEqual({ view: "evaluations", id });
    expect(parseRoute("#evaluations/new")).toEqual({ view: "evaluations", id: "new" });
    expect(parseRoute("#evaluations/new/limits")).toEqual({ view: "evaluations", id: "new" });
    expect(parseRoute("#publish")).toEqual({ view: "publish" });
    expect(parseRoute("#catalog")).toEqual({ view: "catalog" });
    expect(parseRoute("#agents")).toEqual({ view: "agents" });
    expect(parseRoute("#run")).toEqual({ view: "run" });
    expect(parseRoute("#standings")).toEqual({ view: "standings" });
    expect(parseRoute(`#agents/${id.toUpperCase()}`)).toEqual({ view: "agents", id });
    expect(parseRoute(`#run/${id.toUpperCase()}`)).toEqual({ view: "run", id });
    expect(parseRoute(`#standings/${id}`)).toEqual({ view: "standings", id });
  });

  it("falls back to the scoreboard for malformed or foreign links", () => {
    for (const hash of [
      "#https://other.invalid",
      "#//other.invalid",
      "#run/invalid",
      "#scoreboard/invalid",
      `#scoreboard/${id}/extra`,
      "#agents/../../runs",
      `#catalog/${id}`,
      "#chat",
      `#chat/${id}`,
      `#run/${id}?next=https://other.invalid`,
      `#standings/${id}/extra`,
    ]) {
      expect(parseRoute(hash)).toEqual({ view: "scoreboard" });
    }
  });

  it("preserves subsecond timings and formats elapsed minutes", () => {
    expect(duration(0)).toBe("0 ms");
    expect(duration(null)).toBe("Unknown");
    expect(duration(12)).toBe("12 ms");
    expect(duration(60_000)).toBe("1m 0s");
  });
});

describe("operator measurements", () => {
  it("preserves the distinctions among zero, missing, and very small values", () => {
    expect(count(null)).toBe("Unknown");
    expect(count(0)).toBe("0");
    expect(hitRate(null, 0)).toBe("Undefined (zero input)");
    expect(hitRate(null, 2)).toBe("Unknown");
    expect(hitRate(0, 2)).toBe("0%");
    expect(hitRate(0.001, 100000)).toBe("<0.01%");
  });
});
