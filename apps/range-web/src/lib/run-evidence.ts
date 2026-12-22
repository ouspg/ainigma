import { isRefusedTrial, type components } from "@ainigma/range-client";

import { count, duration, hitRate, runStatus } from "./format.ts";

type Run = components["schemas"]["Standing"];
type EvidenceField<T = Run> = readonly [label: string, value: (run: T) => string];
type RunResult = Pick<
  Run,
  "status" | "target_state" | "solved_at" | "points" | "attempts" | "reason"
>;
type OutcomeKind =
  | Exclude<Run["status"], "completed">
  | "solved"
  | "partial"
  | "unsolved"
  | "refused"
  | "failed";
type TaskTiming = Pick<
  Run,
  | "status"
  | "points"
  | "reason"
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

export function score(run: Run) {
  return `${points(run.points)} / ${points(run.max_points)}`;
}

export function configurationField(
  { configuration }: Pick<Run, "configuration">,
  key: "model" | "harness" | "effort",
): string {
  const value = configuration?.[key];
  if (configuration && key === "effort" && value === undefined) return "Provider default";
  return typeof value === "string" && value.trim() ? value : "Unavailable";
}

export function runOutcome(run: RunResult): { kind: OutcomeKind; label: string } {
  if (isRefusedTrial(run)) return { kind: "refused", label: "Refused" };
  if (run.target_state === "failed")
    return {
      kind: "failed",
      label:
        run.status === "completed" ? "Target failed" : `${runStatus[run.status]} · Target failed`,
    };
  if (run.status !== "completed") return { kind: run.status, label: runStatus[run.status] };
  if (run.solved_at) return { kind: "solved", label: "Solved" };
  if (run.points > 0) return { kind: "partial", label: "Partially solved" };
  return {
    kind: "unsolved",
    label: run.attempts === 0 ? "Unsolved · no answers submitted" : "Unsolved",
  };
}

export function runStatusLabel(run: RunResult) {
  return runOutcome(run).label;
}

export const runSummary = [
  ["Run status", runStatusLabel],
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
      if (isRefusedTrial(run)) return "Refused";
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
