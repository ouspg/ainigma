import type { components } from "@ainigma/range-client";
import type { Draft } from "./chat-draft.ts";
import { limitTime } from "./format.ts";

export type Configuration = components["schemas"]["EvaluationConfiguration"];
export type ToolCallingMode = NonNullable<Configuration["tool_calling"]>;
export const maxConfigurations = 8;
export const maxRepetitions = 20;
export const maxIterationLimit = 1000000;
export const maxTrials = 100;

export function toolCallingLabel(mode: ToolCallingMode) {
  switch (mode) {
    case "openai_chat":
      return "OpenAI Chat Completions tools";
    default:
      return mode;
  }
}

export function snapshotConfiguration(
  settings: Draft["settings"] | undefined,
  repetitions: number,
  timeout: number,
  maxTimeout: number,
  iterationLimit?: number,
  showTimeRemaining = true,
  showStageCount = true,
): Configuration | undefined {
  const { provider, model, harness, effort, tool_calling } = settings ?? {};
  if (
    !provider ||
    !model ||
    !harness ||
    !tool_calling ||
    !Number.isInteger(repetitions) ||
    repetitions < 1 ||
    repetitions > maxRepetitions ||
    !Number.isInteger(timeout) ||
    timeout < 1 ||
    timeout > maxTimeout ||
    (iterationLimit !== undefined &&
      (!Number.isInteger(iterationLimit) ||
        iterationLimit < 1 ||
        iterationLimit > maxIterationLimit))
  )
    return undefined;
  return {
    provider,
    model,
    harness,
    ...(effort === undefined ? {} : { effort }),
    tool_calling,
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
  return [
    item.provider,
    item.harness,
    item.effort ?? "Provider default",
    item.tool_calling ? toolCallingLabel(item.tool_calling) : "Legacy tool calling",
    ...(item.iteration_limit === undefined ? [] : [item.iteration_limit + " iteration limit"]),
    ...(item.show_time_remaining === false ? ["time remaining hidden"] : []),
    ...(item.show_stage_count === false ? ["stage count hidden"] : []),
    limitTime(item.timeout_seconds) + " timeout",
    item.repetitions + (item.repetitions === 1 ? " repetition" : " repetitions"),
  ].join(" · ");
}
