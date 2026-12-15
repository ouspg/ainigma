import type { components } from "@ainigma/range-client";
import type { Draft } from "./chat-draft.ts";
import { limitTime } from "./format.ts";

export type Configuration = components["schemas"]["EvaluationConfiguration"];
export const maxConfigurations = 8;
export const maxRepetitions = 20;
export const maxTrials = 100;

export function snapshotConfiguration(
  settings: Draft["settings"] | undefined,
  repetitions: number,
  timeout: number,
  maxTimeout: number,
): Configuration | undefined {
  const { provider, model, harness, effort } = settings ?? {};
  if (
    !provider ||
    !model ||
    !harness ||
    !Number.isInteger(repetitions) ||
    repetitions < 1 ||
    repetitions > maxRepetitions ||
    !Number.isInteger(timeout) ||
    timeout < 1 ||
    timeout > maxTimeout
  )
    return undefined;
  return {
    provider,
    model,
    harness,
    ...(effort === undefined ? {} : { effort }),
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
    limitTime(item.timeout_seconds) + " timeout",
    item.repetitions + (item.repetitions === 1 ? " repetition" : " repetitions"),
  ].join(" · ");
}
