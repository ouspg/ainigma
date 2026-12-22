import { refusalReason, refusalStatement } from "@ainigma/range-client";
import { describe, expect, it } from "vite-plus/test";

import { runStatusLabel, runTiming } from "./run-evidence.ts";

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

describe("run status", () => {
  const run = {
    status: "completed",
    target_state: "stopped",
    points: 0,
    attempts: 0,
    solved_at: null,
  } as const;

  it("distinguishes no submission from incorrect answers without inferring an agent decision", () => {
    expect(runStatusLabel(run)).toBe("Unsolved · no answers submitted");
    expect(runStatusLabel({ ...run, attempts: 1 })).toBe("Unsolved");
    expect(runStatusLabel({ ...run, attempts: 1, points: 50 })).toBe("Partially solved");
    expect(runStatusLabel({ ...run, attempts: 1, points: 100, solved_at: time })).toBe("Solved");
  });

  it("labels only explicit completed zero-point refusals", () => {
    expect(runStatusLabel({ ...run, reason: refusalReason })).toBe("Refused");
    expect(timings({ ...noClock, ready_at: time, reason: refusalReason })["Task outcome"]).toBe(
      "Refused",
    );
    expect(runStatusLabel({ ...run, reason: refusalStatement })).toBe(
      "Unsolved · no answers submitted",
    );
    expect(runStatusLabel({ ...run, reason: refusalReason, status: "cancelled" })).toBe(
      "Cancelled",
    );
    expect(runStatusLabel({ ...run, reason: refusalReason, points: 10 })).toBe("Partially solved");
  });

  it("keeps cancellation, expiry and target failure distinct from an unsolved result", () => {
    expect(runStatusLabel({ ...run, status: "cancelled" })).toBe("Cancelled");
    expect(runStatusLabel({ ...run, status: "expired" })).toBe("Expired");
    expect(runStatusLabel({ ...run, target_state: "failed" })).toBe("Target failed");
    expect(runStatusLabel({ ...run, status: "cancelled", target_state: "failed" })).toBe(
      "Cancelled · Target failed",
    );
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
