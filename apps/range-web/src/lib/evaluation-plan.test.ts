import { createRangeClient } from "@ainigma/range-client";
import { describe, expect, it } from "vite-plus/test";
import {
  resultMatrix,
  evaluationGroups,
  evaluationTrialCounts,
  matchesHistory,
  type EvaluationSummary,
} from "./evaluation-history.ts";
import {
  configurationDescription,
  evaluationTrialCapacity,
  parallelismPolicyIssue,
  plannedConfigurations,
  sameConfiguration,
  snapshotConfiguration,
  trialCount,
  type Configuration,
  type EvaluationPolicy,
  type HarnessTool,
} from "./evaluation-plan.ts";

const settings = {
  provider: "chatgpt",
  model: "model",
  harness: "codex",
  effort: undefined,
  tool_calling: "openai_chat" as const,
  tools: ["http"] as HarnessTool[],
};
const first: Configuration = {
  provider: "chatgpt",
  model: "model",
  harness: "codex",
  tool_calling: "openai_chat" as const,
  tools: ["http"],
  show_time_remaining: true,
  show_stage_count: true,
  repetitions: 2,
  timeout_seconds: 300,
};
const second: Configuration = { ...first, effort: "high", repetitions: 3 };
const policy: EvaluationPolicy = {
  max_configurations: 4,
  max_tasks: 12,
  max_repetitions: 5,
  max_iteration_limit: 250,
  max_trials: 30,
  max_timeout_seconds: 3600,
  max_active_runs: 3,
  runner_slots: 4,
};

describe("evaluation policy", () => {
  it("rejects missing and malformed server limits through the range client", async () => {
    const api = createRangeClient("http://localhost");
    const read = (body: unknown) =>
      api.GET("/v1/evaluations/policy", { fetch: async () => Response.json(body) });
    await expect(read(policy)).resolves.toMatchObject({ data: policy });
    const largestPool = { ...policy, runner_slots: 2 ** 32 - 1 };
    await expect(read(largestPool)).resolves.toMatchObject({ data: largestPool });
    await expect(read(null)).rejects.toThrow("Invalid range response");
    for (const key of Object.keys(policy) as (keyof EvaluationPolicy)[]) {
      const partial: Partial<EvaluationPolicy> = { ...policy };
      delete partial[key];
      await expect(read(partial)).rejects.toThrow("Invalid range response");
      for (const value of ["2", 0, -1, 1.5, 2 ** 32]) {
        await expect(read({ ...policy, [key]: value })).rejects.toThrow("Invalid range response");
      }
    }
  });

  it("requires whole positive values for both parallel limits", () => {
    const maximum = policy.max_active_runs;
    expect(parallelismPolicyIssue(policy, 1, 1)).toBe("");
    expect(parallelismPolicyIssue(policy, maximum, 1)).toBe("");
    expect(parallelismPolicyIssue(policy, 1, maximum)).toBe("");
    for (const invalid of [NaN, -1, 0, 1.5, maximum + 1]) {
      expect(parallelismPolicyIssue(policy, invalid, 1)).toContain("parallel challenges");
      expect(parallelismPolicyIssue(policy, 1, invalid)).toContain(
        "parallel repetitions per challenge",
      );
    }
  });

  it.each([
    { runner_slots: 4, max_active_runs: 6 },
    { runner_slots: 6, max_active_runs: 4 },
  ])(
    "limits combined parallelism with $runner_slots runner slots and a per-agent limit of $max_active_runs",
    (limits) => {
      const limitedPolicy = { ...policy, ...limits };
      expect(evaluationTrialCapacity(limitedPolicy)).toBe(4);
      expect(parallelismPolicyIssue(limitedPolicy, 2, 2)).toBe("");
      expect(parallelismPolicyIssue(limitedPolicy, 2, 3)).toContain("4 trial slots");
      expect(parallelismPolicyIssue(limitedPolicy, 3, 2)).toContain("4 trial slots");
    },
  );

  it.each([
    { runner_slots: 1, max_active_runs: 3 },
    { runner_slots: 3, max_active_runs: 1 },
  ])(
    "permits only serial trials with $runner_slots runner slots and a per-agent limit of $max_active_runs",
    (limits) => {
      const limitedPolicy = { ...policy, ...limits };
      expect(evaluationTrialCapacity(limitedPolicy)).toBe(1);
      expect(parallelismPolicyIssue(limitedPolicy, 1, 1)).toBe("");
      expect(parallelismPolicyIssue(limitedPolicy, 2, 1)).toContain("parallel challenges");
      expect(parallelismPolicyIssue(limitedPolicy, 1, 2)).toContain(
        "parallel repetitions per challenge",
      );
    },
  );

  it("rejects parallelism when trial capacity is unavailable", () => {
    for (const limit of [0, -1, 1.5, NaN, Infinity, Number.MAX_SAFE_INTEGER + 1]) {
      for (const key of ["runner_slots", "max_active_runs"]) {
        const invalidPolicy = { ...policy, [key]: limit };
        expect(evaluationTrialCapacity(invalidPolicy)).toBeUndefined();
        expect(parallelismPolicyIssue(invalidPolicy, 1, 1)).toContain("capacity is unavailable");
      }
    }
  });
});

describe("evaluation plan", () => {
  it("uses the current configuration when starting a single-setting plan", () => {
    const current = snapshotConfiguration(settings, policy, 2, 300, 3600);
    expect(current).toEqual(first);
    expect(current).not.toHaveProperty("effort");
    expect(plannedConfigurations([], current)).toEqual([first]);
  });

  it("runs only the added snapshots in a multi-configuration plan", () => {
    const current = { ...first, effort: "low" };
    const plan = plannedConfigurations([first, second], current);
    expect(plan).toEqual([first, second]);
    expect(trialCount(4, plan)).toBe(20);
    expect(trialCount(0, plan)).toBe(0);
  });

  it("requires complete settings and integral limits within the pinned release", () => {
    expect(
      snapshotConfiguration({ ...settings, harness: undefined }, policy, 1, 60, 300),
    ).toBeUndefined();
    expect(
      snapshotConfiguration({ ...settings, tool_calling: undefined }, policy, 1, 60, 300),
    ).toBeUndefined();
    expect(snapshotConfiguration({ ...settings, tools: [] }, policy, 1, 60, 300)).toBeUndefined();
    expect(snapshotConfiguration(settings, policy, 0, 60, 300)).toBeUndefined();
    expect(snapshotConfiguration(settings, policy, 6, 60, 300)).toBeUndefined();
    expect(snapshotConfiguration(settings, policy, 1, 60.5, 300)).toBeUndefined();
    expect(snapshotConfiguration(settings, policy, 1, 301, 300)).toBeUndefined();
    expect(snapshotConfiguration(settings, policy, 1, 60, 300, 0)).toBeUndefined();
    expect(snapshotConfiguration(settings, policy, 1, 60, 300, 251)).toBeUndefined();
    expect(snapshotConfiguration(settings, policy, 1, 60, 300, 1.5)).toBeUndefined();
    expect(snapshotConfiguration(settings, policy, 5, 1, 300)).toMatchObject({
      repetitions: 5,
      timeout_seconds: 1,
    });
    expect(snapshotConfiguration(settings, policy, 5, 1, 300, 250)).toMatchObject({
      repetitions: 5,
      timeout_seconds: 1,
      iteration_limit: 250,
      show_time_remaining: true,
      show_stage_count: true,
    });
    expect(
      snapshotConfiguration(settings, policy, 1, 60, 300, undefined, false, false),
    ).toMatchObject({
      show_time_remaining: false,
      show_stage_count: false,
    });
  });

  it("treats a different timeout, repetition count, or thinking level as a distinct configuration", () => {
    expect(sameConfiguration(first, { ...first })).toBe(true);
    expect(sameConfiguration(first, { ...first, repetitions: 3 })).toBe(false);
    expect(sameConfiguration(first, { ...first, timeout_seconds: 301 })).toBe(false);
    expect(sameConfiguration(first, { ...first, iteration_limit: 50 })).toBe(false);
    expect(sameConfiguration(first, { ...first, effort: "high" })).toBe(false);
    expect(sameConfiguration(first, { ...first, tools: ["http", "shell"] })).toBe(false);
    expect(sameConfiguration(first, { ...first, show_time_remaining: false })).toBe(false);
    expect(sameConfiguration(first, { ...first, show_stage_count: false })).toBe(false);
    const { tool_calling: _toolCalling, ...withoutToolCalling } = first;
    expect(sameConfiguration(first, withoutToolCalling)).toBe(false);
  });

  it("describes the frozen tool-calling mode and optional iteration limit", () => {
    expect(configurationDescription(first)).toContain("OpenAI Chat Completions tools");
    expect(configurationDescription(first)).toContain("Tools: HTTP");
    expect(configurationDescription({ ...first, tools: ["shell", "http"] })).toContain(
      "Tools: HTTP, Shell",
    );
    expect(configurationDescription({ ...first, iteration_limit: 50 })).toContain(
      "50 iteration limit",
    );
    expect(
      configurationDescription({ ...first, show_time_remaining: false, show_stage_count: false }),
    ).toContain("time remaining hidden · stage count hidden");
  });
});

describe("evaluation results", () => {
  it("counts deleted runs as finished separately from trials cancelled before starting", () => {
    const trial = {
      task_id: "challenge",
      task_key: "Challenge",
      configuration_index: 0,
      repetition: 1,
      run_id: null,
      status: "cancelled" as const,
      points: null,
      max_points: 10,
      elapsed_ms: null,
    };
    expect(evaluationTrialCounts([trial, { ...trial, repetition: 2, deleted: true }])).toEqual({
      running: 0,
      queued: 0,
      deleted: 1,
      finished: 1,
      total: 2,
      cancelledBeforeStart: 1,
    });
  });

  it("keeps averages for the same challenge separate by configuration", () => {
    const trial = {
      task_id: "challenge-b",
      task_key: "Beta",
      configuration_index: 0,
      repetition: 1,
      run_id: "run-one",
      status: "completed" as const,
      points: 90,
      max_points: 100,
      elapsed_ms: 5000,
    };
    const average = {
      configuration_index: 0,
      task_id: trial.task_id,
      planned: 2,
      finished: 1,
      mean_points: 90,
      mean_elapsed_ms: 5000,
    };
    const groups = evaluationGroups({
      evaluation_id: "evaluation",
      release_id: "release",
      agent_id: "agent",
      created_at: "2026-01-02T00:00:00Z",
      status: "running",
      max_parallel_challenges: 2,
      max_parallel_repetitions: 2,
      configurations: [first, second],
      trials: [
        {
          ...trial,
          repetition: 2,
          run_id: "run-two",
          status: "running",
          points: null,
          elapsed_ms: null,
        },
        { ...trial, configuration_index: 1, points: 15 },
        trial,
        { ...trial, task_id: "challenge-a", task_key: "Alpha", max_points: 900 },
      ],
      averages: [
        { ...average, configuration_index: 1, planned: 3, mean_points: 15 },
        { ...average, task_id: "challenge-a" },
        average,
      ],
    });
    expect(
      groups[0]?.challenges.map(({ trial, planned, inspectRunId }) => [
        trial.task_key,
        planned,
        inspectRunId,
      ]),
    ).toEqual([
      ["Alpha", 1, "run-one"],
      ["Beta", 2, "run-two"],
    ]);
    expect(
      groups[0]?.challenges.map((item) => [item.trial.max_points, item.average?.mean_points]),
    ).toEqual([
      [900, 90],
      [100, 90],
    ]);
    expect(groups[1]?.challenges[0]?.average?.mean_points).toBe(15);
    expect(
      resultMatrix(groups).map(({ name, entries }) => [
        name,
        ...entries.map((item) => item?.average?.mean_points),
      ]),
    ).toEqual([
      ["Alpha", 90, undefined],
      ["Beta", 90, 15],
    ]);
  });
});

describe("evaluation history", () => {
  it("matches variants and saved release IDs within the selected status", () => {
    const item: EvaluationSummary = {
      evaluation_id: "evaluation-1",
      release_id: "release-1",
      agent_id: "agent-1",
      created_at: "2026-01-02T00:00:00Z",
      status: "running",
      max_parallel_challenges: 1,
      max_parallel_repetitions: 1,
      configurations: [first, { model: "other-model", harness: "shell-harness" }],
      trial_count: 12,
      finished_count: 3,
    };
    expect(matchesHistory(item, "other-model shell", "running")).toBe(true);
    expect(matchesHistory(item, "codex release-1", "")).toBe(true);
    expect(matchesHistory(item, "other-model", "completed")).toBe(false);
    expect(matchesHistory(item, "codex nonexistent", "")).toBe(false);
  });
});
