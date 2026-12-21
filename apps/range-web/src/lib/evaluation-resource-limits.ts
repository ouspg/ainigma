import {
  effectiveRunnerLimits,
  effectiveSandboxLimits,
  type components,
} from "@ainigma/range-client";
import { count } from "./format.ts";

type ExecutionPolicy = components["schemas"]["ExecutionPolicy"];
type Task = components["schemas"]["VersionedTask"];
type Trial = components["schemas"]["EvaluationTrial"];
type LimitField<Key extends string> = readonly [key: Key, label: string, unit: string];

const runnerFields = [
  ["memory_mib", "Memory", " MiB"],
  ["tmp_mib", "Temporary storage", " MiB"],
  ["pids", "Processes", ""],
  ["cpu_percent", "CPU quota", "%"],
] as const satisfies readonly LimitField<keyof NonNullable<Task["runner_limits"]>>[];

const sandboxFields = [
  ["cpus", "CPUs", ""],
  ["memory_mib", "Memory", " MiB"],
] as const satisfies readonly LimitField<keyof NonNullable<Task["sandbox_limits"]>>[];

function describeLimits<Key extends string>(
  fields: readonly LimitField<Key>[],
  declared: Partial<Record<Key, number>>,
  effective?: Readonly<Record<Key, number>>,
) {
  return fields
    .flatMap(([key, label, unit]) => {
      const value = declared[key];
      if (value === undefined) return [];
      const cap = effective?.[key] ?? value;
      const displayed = `${label} ${count(cap)}${unit}`;
      return [
        cap < value
          ? `${displayed} (deployment ceiling, declared ${count(value)}${unit})`
          : displayed,
      ];
    })
    .join(" · ");
}

export function deploymentResourceLimits(execution: ExecutionPolicy) {
  return {
    runner: describeLimits(runnerFields, effectiveRunnerLimits(execution)),
    sandbox: describeLimits(sandboxFields, effectiveSandboxLimits(execution)),
  };
}

export function effectiveTaskLimitDetails(
  task: Pick<Task, "runner_limits" | "sandbox_limits">,
  execution?: ExecutionPolicy,
) {
  if (!execution) return [];
  const { runner_limits: runner, sandbox_limits: sandbox } = task;
  const runnerDetail =
    runner && describeLimits(runnerFields, runner, effectiveRunnerLimits(execution, runner));
  const sandboxDetail =
    sandbox && describeLimits(sandboxFields, sandbox, effectiveSandboxLimits(execution, sandbox));
  return [
    ...(runnerDetail ? ["Runner container caps · " + runnerDetail] : []),
    ...(sandboxDetail ? ["Range sandbox caps · " + sandboxDetail] : []),
  ];
}

export function declaredTaskLimits(task: Pick<Task, "runner_limits" | "sandbox_limits">) {
  const runner = task.runner_limits && describeLimits(runnerFields, task.runner_limits);
  const sandbox = task.sandbox_limits && describeLimits(sandboxFields, task.sandbox_limits);
  return [
    ...(runner ? ["Runner container · " + runner] : []),
    ...(sandbox ? ["Challenge sandbox · " + sandbox] : []),
  ].join(". ");
}

export function declaredTaskLimitDetails(
  trials: readonly Pick<Trial, "task_id" | "task_key" | "runner_limits" | "sandbox_limits">[],
) {
  const rows = new Map<string, readonly [string, string]>();
  for (const trial of trials) {
    if (rows.has(trial.task_id)) continue;
    const limits = declaredTaskLimits(trial);
    if (limits) rows.set(trial.task_id, [trial.task_key, limits]);
  }
  return [...rows.values()];
}
