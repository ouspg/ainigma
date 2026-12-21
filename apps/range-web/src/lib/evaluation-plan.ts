import type { components } from "@ainigma/range-client";
import type { Draft } from "./chat-draft.ts";
import { count, limitTime, providerLabel } from "./format.ts";

export type Configuration = components["schemas"]["EvaluationConfiguration"];
export type EvaluationPolicy = components["schemas"]["EvaluationPolicy"];
export type ToolCallingMode = NonNullable<Configuration["tool_calling"]>;
export type HarnessTool = NonNullable<Configuration["tools"]>[number];
export const harnessTools: readonly HarnessTool[] = ["http", "shell"];
export const defaultHarnessTools: readonly HarnessTool[] = ["http"];

function withinEvaluationLimit(value: number, maximum: number) {
  return Number.isSafeInteger(value) && value >= 1 && value <= maximum;
}

export function evaluationTimeoutLimit(policy: EvaluationPolicy, releaseDuration: number) {
  return Math.min(policy.max_timeout_seconds, releaseDuration);
}

export function evaluationTrialCapacity(policy: EvaluationPolicy) {
  const { max_active_runs, runner_slots } = policy;
  if (
    !withinEvaluationLimit(max_active_runs, Number.MAX_SAFE_INTEGER) ||
    !withinEvaluationLimit(runner_slots, Number.MAX_SAFE_INTEGER)
  )
    return undefined;
  return Math.min(max_active_runs, runner_slots);
}

export function parallelismPolicyIssue(
  policy: EvaluationPolicy,
  parallelChallenges: number,
  parallelRepetitions: number,
) {
  const maximum = evaluationTrialCapacity(policy);
  if (maximum === undefined) return "Evaluation trial capacity is unavailable.";
  if (!withinEvaluationLimit(parallelChallenges, maximum))
    return `Enter a whole number from 1 to ${count(maximum)} for parallel challenges.`;
  if (!withinEvaluationLimit(parallelRepetitions, maximum))
    return `Enter a whole number from 1 to ${count(maximum)} for parallel repetitions per challenge.`;
  if (parallelChallenges * parallelRepetitions > maximum)
    return `${count(parallelChallenges)} × ${count(parallelRepetitions)} exceeds the limit of ${count(maximum)} trial slots. Reduce either value.`;
  return "";
}

export function configurationPolicyIssue(
  policy: EvaluationPolicy,
  repetitions: number,
  iterationLimit: number | undefined,
) {
  if (!withinEvaluationLimit(repetitions, policy.max_repetitions))
    return `Enter a whole number from 1 to ${count(policy.max_repetitions)} for repetitions per challenge.`;
  if (
    iterationLimit !== undefined &&
    !withinEvaluationLimit(iterationLimit, policy.max_iteration_limit)
  )
    return `Enter a whole iteration limit from 1 to ${count(policy.max_iteration_limit)}, or leave it empty.`;
  return "";
}

export function toolCallingLabel(mode: ToolCallingMode) {
  switch (mode) {
    case "openai_chat":
      return "OpenAI Chat Completions tools";
    default:
      return mode;
  }
}

export function harnessToolLabel(tool: HarnessTool) {
  switch (tool) {
    case "http":
      return "HTTP";
    case "shell":
      return "Shell";
    default:
      return tool;
  }
}

export function configurationTools(
  configuration: { readonly tools?: readonly HarnessTool[] } | undefined,
): readonly HarnessTool[] {
  const selected = configuration?.tools ?? defaultHarnessTools;
  return harnessTools.filter((tool) => selected.includes(tool));
}

export function validHarnessTools(tools: unknown): tools is readonly HarnessTool[] {
  return (
    Array.isArray(tools) &&
    tools.length >= 1 &&
    tools.length <= harnessTools.length &&
    new Set(tools).size === tools.length &&
    tools.every((tool) => typeof tool === "string" && harnessTools.includes(tool as HarnessTool))
  );
}

export function snapshotConfiguration(
  settings: Draft["settings"] | undefined,
  policy: EvaluationPolicy,
  repetitions: number,
  timeout: number,
  maxTimeout: number,
  iterationLimit?: number,
  showTimeRemaining = true,
  showStageCount = true,
): Configuration | undefined {
  const { provider, model, harness, effort, tool_calling, tools } = settings ?? {};
  if (
    !provider ||
    !model ||
    !harness ||
    !tool_calling ||
    !validHarnessTools(tools) ||
    !withinEvaluationLimit(timeout, maxTimeout) ||
    configurationPolicyIssue(policy, repetitions, iterationLimit)
  )
    return undefined;
  return {
    provider,
    model,
    harness,
    ...(effort === undefined ? {} : { effort }),
    tool_calling,
    tools: [...configurationTools({ tools })],
    ...(iterationLimit === undefined ? {} : { iteration_limit: iterationLimit }),
    show_time_remaining: showTimeRemaining,
    show_stage_count: showStageCount,
    repetitions,
    timeout_seconds: timeout,
  };
}

export function sameConfiguration(left: Configuration, right: Configuration) {
  return (
    left.provider === right.provider &&
    left.model === right.model &&
    left.harness === right.harness &&
    left.effort === right.effort &&
    left.tool_calling === right.tool_calling &&
    configurationTools(left).join(",") === configurationTools(right).join(",") &&
    left.iteration_limit === right.iteration_limit &&
    (left.show_time_remaining ?? true) === (right.show_time_remaining ?? true) &&
    (left.show_stage_count ?? true) === (right.show_stage_count ?? true) &&
    left.repetitions === right.repetitions &&
    left.timeout_seconds === right.timeout_seconds
  );
}

export function plannedConfigurations(configurations: Configuration[], current?: Configuration) {
  return configurations.length || !current ? configurations : [current];
}

export function trialCount(taskCount: number, configurations: Configuration[]) {
  return taskCount * configurations.reduce((sum, item) => sum + item.repetitions, 0);
}

export function configurationDescription(item: Configuration) {
  const tools = configurationTools(item).map(harnessToolLabel);
  return [
    providerLabel(item.provider),
    item.harness,
    item.effort ?? "Provider default",
    item.tool_calling ? toolCallingLabel(item.tool_calling) : "Legacy tool calling",
    ...(tools.length ? ["Tools: " + tools.join(", ")] : []),
    ...(item.iteration_limit === undefined ? [] : [item.iteration_limit + " iteration limit"]),
    ...(item.show_time_remaining === false ? ["time remaining hidden"] : []),
    ...(item.show_stage_count === false ? ["stage count hidden"] : []),
    limitTime(item.timeout_seconds) + " timeout",
    item.repetitions + (item.repetitions === 1 ? " repetition" : " repetitions"),
  ].join(" · ");
}
