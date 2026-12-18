import type { components } from "@ainigma/range-client";
import { describe, expect, it } from "vite-plus/test";
import { ingressLimitSummary, orderedTasks } from "./evaluation-targets.ts";

type Task = components["schemas"]["VersionedTask"];

function task(overrides: Partial<Task> = {}): Task {
  return {
    task_id: "00000000-0000-4000-8000-000000000001",
    task_key: "challenge",
    version: "1.0.0",
    previous_version: null,
    image_digest: "a".repeat(64),
    points: 100,
    rate_limit_enabled: true,
    max_concurrent_sessions: 8,
    bucket_capacity: 60,
    refill_tokens: 60,
    refill_period_seconds: 60,
    rolling_hour_limit: 1000,
    ...overrides,
  };
}

describe("copied benchmarks", () => {
  const tasks = ["a", "b", "c"].map((task_id) => task({ task_id }));

  it("keeps historical trial order across variants and repeated attempts", () => {
    const selection = new Set(["c", "c", "a", "a", "c", "a"]);
    expect(orderedTasks(tasks, selection)?.map((item) => item.task_id)).toEqual(["c", "a", "b"]);
    expect(orderedTasks(tasks)).toEqual(tasks);
  });

  it("does not substitute a different challenge when a target is missing", () => {
    expect(orderedTasks(tasks, new Set(["a", "missing"]))).toBeUndefined();
  });
});

describe("ingress limit summary", () => {
  it("renders every effective rate limit", () => {
    expect(ingressLimitSummary(task())).toEqual([
      "8 concurrent sessions",
      "60 burst requests",
      "60 requests per 1 min",
      "1,000 requests per hour",
    ]);
    expect(ingressLimitSummary(task({ max_concurrent_sessions: 1 }))[0]).toBe(
      "1 concurrent session",
    );
  });

  it("shows when rate limiting is disabled", () => {
    expect(ingressLimitSummary(task({ rate_limit_enabled: false }))).toEqual([
      "Rate limits disabled",
    ]);
  });
});
