import { describe, expect, it } from "vite-plus/test";

import { runTiming } from "./run-evidence.ts";

const time = "2026-01-01T00:00:00Z";
const noClock = {
  requested_at: null,
  provisioning_ms: null,
  elapsed_to_solve_ms: null,
  time_to_solve_ms: null,
  unsolved_observation_ms: null,
};

function timings(run: Parameters<(typeof runTiming)[number][1]>[0]) {
  return Object.fromEntries(runTiming.map(([label, value]) => [label, value(run)]));
}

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
