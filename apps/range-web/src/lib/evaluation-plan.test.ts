import { createRangeClient } from "@ainigma/range-client";
import { describe, expect, it } from "vite-plus/test";
import {
  evaluationPolicyScopes,
  evaluationProviderScope,
  evaluationReleaseLimits,
} from "./evaluation-limits.ts";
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
import {
  declaredTaskLimitDetails,
  deploymentResourceLimits,
  effectiveTaskLimitDetails,
} from "./evaluation-resource-limits.ts";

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
  execution: {
    acp_message_bytes: 4096,
    acp_session_bytes: 16384,
    acp_session_lines: 512,
    artifact_build_seconds: 2400,
    chatgpt_models_seconds: 9,
    chatgpt_turn_seconds: 75,
    compatible_request_seconds: 13,
    container_cpus: 2,
    container_memory_mib: 384,
    container_pids: 128,
    container_tmp_mib: 96,
    forwarder_http_seconds: 5,
    http_tool_seconds: 7,
    shell_tool_seconds: 12,
    max_inference_attempts: 6,
    max_pending_trace_bytes: 4096,
    max_pending_trace_events: 256,
    provider_connect_seconds: 4,
    range_handler_seconds: 14,
    range_provider_handler_seconds: 15,
    range_request_seconds: 19,
    runner_command_seconds: 21,
    runner_proxy_start_seconds: 11,
    sandbox_command_seconds: 31,
    sandbox_create_seconds: 80,
    sandbox_cpus: 4,
    sandbox_image_seconds: 303,
    sandbox_memory_mib: 4096,
    sandbox_tmp_mib: 96,
    sandbox_run_mib: 32,
    sandbox_pids: 192,
    sandbox_nofile: 512,
    sandbox_probe_ms: 250,
    sandbox_ready_seconds: 33,
    target_gateway_ms: 4200,
    telemetry_batch_attempts: 4,
    telemetry_batch_seconds: 15,
    telemetry_recovery_seconds: 95,
    single_decision_runner_seconds: 130,
    single_decision_host_seconds: 135,
    single_decision_session_seconds: 103,
    single_decision_http_seconds: 4,
    single_decision_max_requests: 60,
  },
  global_resource_limit: 16,
  max_agent_mutations_per_minute: 45,
  max_absolute_lifetime_seconds: 5400,
  max_configurations: 4,
  max_tasks: 12,
  max_repetitions: 5,
  max_iteration_limit: 250,
  max_trials: 30,
  max_timeout_seconds: 3600,
  max_active_runs: 3,
  max_concurrent_provisioning: 3,
  provisioning_timeout_seconds: 420,
  runner_lease_seconds: 180,
  runner_slots: 4,
};

describe("challenge resource limits", () => {
  it("shows shared ceilings once and scopes declared caps to their resource", () => {
    const execution = policy.execution;
    expect(deploymentResourceLimits(execution)).toEqual({
      runner: "Memory 384 MiB · Temporary storage 96 MiB · Processes 128 · CPU quota 200%",
      sandbox: "CPUs 4 · Memory 4,096 MiB",
    });
    expect(effectiveTaskLimitDetails({}, execution)).toEqual([]);
    expect(effectiveTaskLimitDetails({ sandbox_limits: { cpus: 2 } }, execution)).toEqual([
      "Range sandbox caps · CPUs 2",
    ]);
    const task = {
      runner_limits: { memory_mib: 192, cpu_percent: 250 },
      sandbox_limits: { cpus: 8, memory_mib: 1024 },
    };
    expect(effectiveTaskLimitDetails(task, execution)).toEqual([
      "Runner container caps · Memory 192 MiB · CPU quota 200% (deployment ceiling, declared 250%)",
      "Range sandbox caps · CPUs 4 (deployment ceiling, declared 8) · Memory 1,024 MiB",
    ]);
    const updated = { ...execution, sandbox_cpus: 12, container_memory_mib: 128 };
    expect(effectiveTaskLimitDetails(task, updated)).toEqual([
      "Runner container caps · Memory 128 MiB (deployment ceiling, declared 192 MiB) · CPU quota 200% (deployment ceiling, declared 250%)",
      "Range sandbox caps · CPUs 8 · Memory 1,024 MiB",
    ]);
    expect(effectiveTaskLimitDetails(task)).toEqual([]);
  });

  it("shows each historical challenge declaration once with its original values", () => {
    const trial = {
      task_id: "challenge-a",
      task_key: "alpha",
      runner_limits: { cpu_percent: 250 },
      sandbox_limits: { cpus: 8 },
    };
    expect(
      declaredTaskLimitDetails([trial, trial, { task_id: "challenge-b", task_key: "beta" }]),
    ).toEqual([["alpha", "Runner container · CPU quota 250%. Challenge sandbox · CPUs 8"]]);
  });
});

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
    for (const key of Object.keys(policy.execution) as (keyof EvaluationPolicy["execution"])[]) {
      const partial: Partial<EvaluationPolicy["execution"]> = { ...policy.execution };
      delete partial[key];
      await expect(read({ ...policy, execution: partial })).rejects.toThrow(
        "Invalid range response",
      );
      await expect(
        read({ ...policy, execution: { ...policy.execution, [key]: 0 } }),
      ).rejects.toThrow("Invalid range response");
    }
  });

  it("displays current server limits by scope and clears them when policy is unavailable", () => {
    const updated = {
      ...policy,
      runner_slots: 2,
      runner_lease_seconds: 240,
      provisioning_timeout_seconds: 600,
      execution: { ...policy.execution, compatible_request_seconds: 24, max_inference_attempts: 1 },
    };
    const displayed = (value?: EvaluationPolicy) =>
      Object.fromEntries(evaluationPolicyScopes(value).flatMap((scope) => scope.limits));
    expect(displayed(policy)["OpenAI-compatible per request"]).toBe("13 s");
    expect(displayed(policy)["Retries per inference"]).toBe("5");
    expect(displayed(updated)).toMatchObject({
      "Max simultaneous trials in the builder": "2",
      "Renewable runner lease": "4 min",
      "Max provisioning time": "10 min",
      "Podman container creation": "1m 20s",
      "Other sandbox worker commands": "31 s",
      "ChatGPT per turn": "1m 15s",
      "OpenAI-compatible per request": "24 s",
      "Retries per inference": "0",
      "Per target request via local forwarder": "5 s",
      "Per HTTP request": "4 s",
    });
    expect(displayed()).toEqual({});
  });

  it("displays each execution policy value from the server", () => {
    const values = (source: EvaluationPolicy) =>
      evaluationPolicyScopes(source).flatMap((scope) => scope.limits.map(([, value]) => value));
    const initial = values(policy);
    for (const key of Object.keys(policy.execution) as (keyof EvaluationPolicy["execution"])[]) {
      const updated = values({ ...policy, execution: { ...policy.execution, [key]: 12345 } });
      expect(
        updated.filter((value, index) => value !== initial[index]),
        key,
      ).toHaveLength(1);
    }
  });

  it("displays each top-level server limit", () => {
    const initial = evaluationPolicyScopes(policy);
    for (const [key, value] of Object.entries(policy)) {
      if (typeof value === "number")
        expect(evaluationPolicyScopes({ ...policy, [key]: value + 1000 }), key).not.toEqual(
          initial,
        );
    }
  });

  it("describes the tighter cap for the selected release", () => {
    const release = {
      release_id: "00000000-0000-4000-8000-000000000001",
      previous_release_id: null,
      track_key: "trial-track",
      version_digest: "a".repeat(64),
      source_revision: "revision",
      published_at: "2026-01-01T10:00:00Z",
      duration_seconds: 600,
      ticket_ttl_seconds: 240,
      tasks: [],
      removed: [],
    };
    expect(evaluationReleaseLimits(policy, release)).toContain("trial-track");
    expect(evaluationReleaseLimits(policy, release)).toContain(
      "Effective trial timeout cap 10 min",
    );
    expect(evaluationReleaseLimits(policy, { ...release, duration_seconds: 5400 })).toContain(
      "Effective trial timeout cap 60 min",
    );
    expect(evaluationReleaseLimits(policy)).toMatch(/^Choose a published release/);
  });

  it("identifies provider scope for both single- and multi-provider plans", () => {
    expect(evaluationProviderScope(["chatgpt"])).toMatch(/^ChatGPT limits apply/);
    expect(evaluationProviderScope(["compatible-local"])).toMatch(
      /^OpenAI-compatible limits apply/,
    );
    expect(evaluationProviderScope(["chatgpt", "compatible-local"])).toContain(
      "Both ChatGPT and OpenAI-compatible models are selected.",
    );
    expect(evaluationProviderScope([undefined])).toMatch(/^Choose a model/);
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
      cancelled: 0,
      expired: 0,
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
