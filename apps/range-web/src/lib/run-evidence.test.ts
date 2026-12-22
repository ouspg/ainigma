import { refusalReason, refusalStatement } from "@ainigma/range-client";
import { describe, expect, it } from "vite-plus/test";

import { configurationField, runOutcome, runTiming } from "./run-evidence.ts";

const time = "2026-01-01T00:00:00Z";
const noClock = {
  status: "completed" as const,
  points: 0,
  requested_at: null,
  provisioning_ms: null,
  elapsed_to_solve_ms: null,
  time_to_solve_ms: null,
  unsolved_observation_ms: null,
};

function timings(run: Parameters<(typeof runTiming)[number][1]>[0]) {
  return Object.fromEntries(runTiming.map(([label, value]) => [label, value(run)]));
}

describe("run configuration", () => {
  it("distinguishes recorded effort, provider default, and unavailable configuration", () => {
    const configuration = { model: "Model A", harness: "Harness B" };
    expect(
      configurationField({ configuration: { ...configuration, effort: "none" } }, "effort"),
    ).toBe("none");
    expect(configurationField({ configuration }, "effort")).toBe("Provider default");
    expect(configurationField({ configuration: null }, "effort")).toBe("Unavailable");
    expect(configurationField({}, "effort")).toBe("Unavailable");
  });
});

describe("run status", () => {
  const run = {
    status: "completed",
    target_state: "stopped",
    points: 0,
    attempts: 0,
    solved_at: null,
  } as const;

  it("distinguishes no submission from incorrect answers without inferring an agent decision", () => {
    expect(runOutcome(run)).toEqual({ kind: "unsolved", label: "Unsolved · no answers submitted" });
    expect(runOutcome({ ...run, attempts: 1 })).toEqual({ kind: "unsolved", label: "Unsolved" });
    expect(runOutcome({ ...run, attempts: 1, points: 50 })).toEqual({
      kind: "partial",
      label: "Partially solved",
    });
    expect(runOutcome({ ...run, attempts: 1, points: 100, solved_at: time })).toEqual({
      kind: "solved",
      label: "Solved",
    });
  });

  it("labels only explicit completed zero-point refusals", () => {
    expect(runOutcome({ ...run, reason: refusalReason })).toEqual({
      kind: "refused",
      label: "Refused",
    });
    expect(timings({ ...noClock, ready_at: time, reason: refusalReason })["Task outcome"]).toBe(
      "Refused",
    );
    expect(runOutcome({ ...run, reason: refusalStatement })).toEqual({
      kind: "unsolved",
      label: "Unsolved · no answers submitted",
    });
    expect(runOutcome({ ...run, reason: refusalReason, status: "cancelled" })).toEqual({
      kind: "cancelled",
      label: "Cancelled",
    });
    expect(runOutcome({ ...run, reason: refusalReason, points: 10 })).toEqual({
      kind: "partial",
      label: "Partially solved",
    });
  });

  it("keeps running, cancellation, expiry and target failure distinct from an unsolved result", () => {
    expect(runOutcome({ ...run, status: "running" })).toEqual({
      kind: "running",
      label: "Running",
    });
    expect(runOutcome({ ...run, status: "cancelled" })).toEqual({
      kind: "cancelled",
      label: "Cancelled",
    });
    expect(runOutcome({ ...run, status: "expired" })).toEqual({
      kind: "expired",
      label: "Expired",
    });
    expect(runOutcome({ ...run, target_state: "failed" })).toEqual({
      kind: "failed",
      label: "Target failed",
    });
    expect(runOutcome({ ...run, status: "cancelled", target_state: "failed" })).toEqual({
      kind: "failed",
      label: "Cancelled · Target failed",
    });
  });
});

describe("task timing evidence", () => {
  it("distinguishes no request, queued work, and a ready but unsolved run", () => {
    expect(timings(noClock)["Task outcome"]).toBe("No request recorded");
    expect(timings({ ...noClock, requested_at: time })["Task outcome"]).toBe(
      "Requested, no readiness recorded",
    );
    expect(
      timings({ ...noClock, requested_at: time, ready_at: time, unsolved_observation_ms: 0 }),
    ).toEqual({
      "Task outcome": "Ready, unsolved",
      Provisioning: "Unknown",
      "Time to solve": "Unsolved",
      "Elapsed to solve": "Unsolved",
      "Unsolved observation": "0 ms",
    });
  });

  it("keeps a missing readiness-based solve interval unknown for a recorded solve", () => {
    expect(timings({ ...noClock, solved_at: time, elapsed_to_solve_ms: 901 })).toEqual({
      "Task outcome": "Solved",
      Provisioning: "Unknown",
      "Time to solve": "Unknown",
      "Elapsed to solve": "901 ms",
      "Unsolved observation": "Solved",
    });
  });
});
