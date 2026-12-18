import type { components } from "@ainigma/range-client";

import { count, duration, hitRate, runStatus } from "./format.ts";

type Run = components["schemas"]["Standing"];
type EvidenceField<T = Run> = readonly [label: string, value: (run: T) => string];
type TaskTiming = Pick<
  Run,
  | "requested_at"
  | "ready_at"
  | "solved_at"
  | "provisioning_ms"
  | "time_to_solve_ms"
  | "elapsed_to_solve_ms"
  | "unsolved_observation_ms"
>;

const pointFormat = new Intl.NumberFormat(undefined, { maximumSignificantDigits: 12 });

export function points(value: number): string {
  return pointFormat.format(value);
}

export function stageProgress(run: Pick<Run, "stages">): string {
  const solved = run.stages.filter((stage) => stage.solved).length;
  return `${count(solved)} / ${count(run.stages.length)}`;
}

function score(run: Run) {
  return `${points(run.points)} / ${points(run.max_points)}`;
}

function configurationField(run: Run, key: "model" | "harness"): string {
  const value = run.configuration?.[key];
  return typeof value === "string" && value.trim() ? value : "Unavailable";
}

export const standingConfigurationColumns = [
  ["Model", (run) => configurationField(run, "model")],
  ["Harness", (run) => configurationField(run, "harness")],
] satisfies EvidenceField[];

export const standingColumns = [
  ["Points", score],
  ["Stages solved", stageProgress],
  ["Status", (run) => runStatus[run.status]],
  ["Elapsed", (run) => duration(run.elapsed_ms)],
  ["Input tokens", (run) => count(run.input_tokens)],
  ["Output tokens", (run) => count(run.output_tokens)],
  ["Cache hit", (run) => hitRate(run.cache_hit_percent, run.input_tokens)],
] satisfies EvidenceField[];

export const runSummary = [
  ["Run status", (run) => runStatus[run.status]],
  ["Points", score],
  ["Stages solved", stageProgress],
  ["Elapsed", (run) => duration(run.elapsed_ms)],
  ["Submission attempts", (run) => count(run.attempts)],
  ["Incorrect attempts", (run) => count(run.incorrect_attempts)],
  ["Ingress admissions", (run) => count(run.http_requests)],
] satisfies EvidenceField[];

export const reportedResources = [
  ["Input tokens", "input_tokens"],
  ["Output tokens", "output_tokens"],
  ["Reasoning tokens", "reasoning_tokens"],
  ["Cache read tokens", "cache_read_tokens"],
  ["Cache write tokens", "cache_write_tokens"],
  ["Uncached input tokens", "uncached_input_tokens"],
  ["Tool calls", "tool_calls"],
] as const;

export const runUsage: EvidenceField[] = [
  ...reportedResources.map(([label, key]): EvidenceField => [label, (run) => count(run[key])]),
  ["Cache hit", (run) => hitRate(run.cache_hit_percent, run.input_tokens)],
];

export const runTiming = [
  [
    "Task outcome",
    (run) => {
      if (run.solved_at) return "Solved";
      if (run.ready_at) return "Ready, unsolved";
      if (run.requested_at) return "Requested, no readiness recorded";
      return "No request recorded";
    },
  ],
  ["Provisioning", (run) => duration(run.provisioning_ms)],
  ["Time to solve", (run) => (run.solved_at ? duration(run.time_to_solve_ms) : "Unsolved")],
  ["Elapsed to solve", (run) => (run.solved_at ? duration(run.elapsed_to_solve_ms) : "Unsolved")],
  [
    "Unsolved observation",
    (run) => (run.solved_at ? "Solved" : duration(run.unsolved_observation_ms)),
  ],
] satisfies EvidenceField<TaskTiming>[];
