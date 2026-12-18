import type { components } from "@ainigma/range-client";
import type { Draft } from "./chat-draft.ts";
import { limitTime } from "./format.ts";

export type Configuration = components["schemas"]["EvaluationConfiguration"];
export type ToolCallingMode = NonNullable<Configuration["tool_calling"]>;
export type HarnessTool = NonNullable<Configuration["tools"]>[number];
export const harnessTools: readonly HarnessTool[] = ["http", "shell"];
export const defaultHarnessTools: readonly HarnessTool[] = ["http"];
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
  return [
    item.provider,
    item.harness,
    item.effort ?? "Provider default",
    item.tool_calling ? toolCallingLabel(item.tool_calling) : "Legacy tool calling",
    "Tools: " + configurationTools(item).map(harnessToolLabel).join(", "),
    ...(item.iteration_limit === undefined ? [] : [item.iteration_limit + " iteration limit"]),
    ...(item.show_time_remaining === false ? ["time remaining hidden"] : []),
    ...(item.show_stage_count === false ? ["stage count hidden"] : []),
    limitTime(item.timeout_seconds) + " timeout",
    item.repetitions + (item.repetitions === 1 ? " repetition" : " repetitions"),
  ].join(" · ");
}
