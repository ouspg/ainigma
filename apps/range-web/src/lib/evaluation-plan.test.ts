import { describe, expect, it } from "vite-plus/test";
import { evaluationGroups } from "./evaluation-history.ts";
import {
  configurationDescription,
  plannedConfigurations,
  sameConfiguration,
  snapshotConfiguration,
  trialCount,
  type Configuration,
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

describe("evaluation plan", () => {
  it("uses the current configuration when starting a single-setting plan", () => {
    const current = snapshotConfiguration(settings, 2, 300, 3600);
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
    expect(snapshotConfiguration({ ...settings, harness: undefined }, 1, 60, 300)).toBeUndefined();
    expect(
      snapshotConfiguration({ ...settings, tool_calling: undefined }, 1, 60, 300),
    ).toBeUndefined();
    expect(snapshotConfiguration({ ...settings, tools: [] }, 1, 60, 300)).toBeUndefined();
    expect(snapshotConfiguration(settings, 0, 60, 300)).toBeUndefined();
    expect(snapshotConfiguration(settings, 21, 60, 300)).toBeUndefined();
    expect(snapshotConfiguration(settings, 1, 60.5, 300)).toBeUndefined();
    expect(snapshotConfiguration(settings, 1, 301, 300)).toBeUndefined();
    expect(snapshotConfiguration(settings, 1, 60, 300, 0)).toBeUndefined();
    expect(snapshotConfiguration(settings, 1, 60, 300, 1000001)).toBeUndefined();
    expect(snapshotConfiguration(settings, 1, 60, 300, 1.5)).toBeUndefined();
    expect(snapshotConfiguration(settings, 20, 1, 300)).toMatchObject({
      repetitions: 20,
      timeout_seconds: 1,
    });
    expect(snapshotConfiguration(settings, 20, 1, 300, 50)).toMatchObject({
      repetitions: 20,
      timeout_seconds: 1,
      iteration_limit: 50,
      show_time_remaining: true,
      show_stage_count: true,
    });
    expect(snapshotConfiguration(settings, 1, 60, 300, undefined, false, false)).toMatchObject({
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
      configurations: [first, second],
      trials: [
        { ...trial, repetition: 2, run_id: null, status: "queued", points: null, elapsed_ms: null },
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
    expect(groups[0]?.runs.map((run) => [run.task_key, run.repetition])).toEqual([
      ["Alpha", 1],
      ["Beta", 1],
      ["Beta", 2],
    ]);
    expect(
      groups[0]?.challenges.map((item) => [item.trial.max_points, item.average?.mean_points]),
    ).toEqual([
      [900, 90],
      [100, 90],
    ]);
    expect(groups[1]?.challenges[0]?.average?.mean_points).toBe(15);
  });
});
