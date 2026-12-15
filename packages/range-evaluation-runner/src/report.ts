import { closeSync, constants, fstatSync, openSync, readSync } from "node:fs";
import { z } from "zod";
import { assignmentSchema, usageSchema } from "./lifecycle.ts";
import { catalogId, codexVersion, reasoningEffort } from "./model.ts";
import { activity, identifier, runId, solved, unsolved } from "./protocol.ts";

const invalid = "Invalid local evaluation";
const assignment = assignmentSchema.unwrap().shape;
const identity = {
  task_id: assignment.task_id,
  task_key: identifier,
};
const milliseconds = z.int().nonnegative();
const completed = {
  ...identity,
  run_id: runId,
  elapsed_ms: milliseconds,
  inference_ms: milliseconds,
  // Zod records silently discard __proto__, even with an enum for keys.
  usage: z.preprocess(
    (value) => (value && Object.hasOwn(value, "__proto__") ? null : value),
    usageSchema,
  ),
  activity,
};
const trial = z.discriminatedUnion("status", [
  z.strictObject({ ...identity, status: z.enum(["failed", "pending"]) }),
  z.strictObject({
    ...completed,
    ...solved,
    time_to_solve_ms: milliseconds.nullable(),
  }),
  z.strictObject({
    ...completed,
    ...unsolved,
    time_to_solve_ms: z.null(),
  }),
]);
const base = {
  kind: z.literal("local-evaluation"),
  release_id: assignment.release_id,
  manifest_digest: z.string().regex(/^[a-f0-9]{64}$/),
  duration_seconds: z.int().min(10).max(3600),
  trials: z.array(trial).min(1),
};
const planModel = z.templateLiteral(["chatgpt:", catalogId]);
const current = {
  ...base,
  schema_version: z.literal(2),
  adapter: identifier,
  provider: planModel,
  effort: reasoningEffort.optional(),
};
const evaluation = z.union([
  z.strictObject({ ...current, harness: z.literal("ainigma-acp-v2") }),
  z.strictObject({
    ...current,
    harness: z.literal("codex"),
    harness_version: z.literal(codexVersion),
  }),
  // Historical v1 reports encoded the adapter as the harness and sometimes
  // the harness as the provider. Keep them readable without live adapters.
  z.strictObject({
    ...base,
    schema_version: z.literal(1),
    harness: identifier,
    provider: z.union([
      planModel,
      z.literal("codex-subagent"),
      z.string().regex(/^codex:0\.171\.0:[a-z0-9][a-z0-9.-]{0,63}$/),
    ]),
  }),
]);

function median(times: number[]) {
  if (!times.length) return null;
  times.sort((a, b) => a - b);
  return (times[Math.floor((times.length - 1) / 2)]! + times[Math.floor(times.length / 2)]!) / 2;
}

function measure(values: (number | undefined)[]) {
  const known = values.filter((value) => value !== undefined);
  const sum = known.reduce((a, b) => a + b, 0);
  if (!Number.isSafeInteger(sum)) throw new Error(invalid);
  return { measured: known.length, subtotal: known.length ? sum : null };
}

/** Descriptive results for one local pilot. No identifiers or model text leave this boundary. */
export function summarize(input: unknown) {
  const parsed = evaluation.safeParse(input);
  if (!parsed.success) throw new Error(invalid);
  const { trials } = parsed.data;
  const duration = parsed.data.duration_seconds * 1000;
  const tasks = new Map<string, string>();
  const keys = new Set<string>();
  const runs = new Set<string>();
  const counts = { solved: 0, unsolved: 0, failed: 0, pending: 0 };
  const times: number[] = [];
  let points = 0;
  for (const row of trials) {
    const { task_id, task_key } = row;
    const task = tasks.get(task_id);
    if (task) {
      if (task !== task_key) throw new Error(invalid);
    } else {
      if (keys.has(task_key)) throw new Error(invalid);
      keys.add(task_key);
      tasks.set(task_id, task_key);
    }
    counts[row.status]++;
    if (!("run_id" in row)) continue;
    const { run_id, time_to_solve_ms } = row;
    if (
      runs.has(run_id) ||
      row.elapsed_ms > duration ||
      row.inference_ms > duration ||
      (time_to_solve_ms !== null && time_to_solve_ms > row.elapsed_ms)
    )
      throw new Error(invalid);
    runs.add(run_id);
    points += row.points;
    if (!Number.isSafeInteger(points)) throw new Error(invalid);
    if (time_to_solve_ms !== null) times.push(time_to_solve_ms);
  }
  const finished = trials.filter((row) => "run_id" in row);
  return {
    kind: "local-evaluation-summary",
    schema_version: 1,
    planned: trials.length,
    ...counts,
    solve_fraction: counts.solved / trials.length,
    points,
    timed_solves: times.length,
    median_time_to_solve_ms: median(times),
    elapsed_ms: measure(finished.map((row) => row.elapsed_ms)),
    inference_ms: measure(finished.map((row) => row.inference_ms)),
    http_requests: measure(finished.map((row) => row.activity.length)),
    usage: Object.fromEntries(
      usageSchema
        .unwrap()
        .keyType.options.map((key) => [key, measure(finished.map((row) => row.usage[key]))]),
    ),
  };
}

function readEvaluation(path: string): unknown {
  const fd = openSync(path, constants.O_RDONLY | constants.O_NONBLOCK);
  try {
    const stat = fstatSync(fd);
    if (!stat.isFile() || stat.size > 1024 * 1024) throw new Error();
    const bytes = Buffer.alloc(stat.size + 1);
    if (readSync(fd, bytes) !== stat.size) throw new Error();
    return JSON.parse(
      new TextDecoder("utf-8", { fatal: true }).decode(bytes.subarray(0, stat.size)),
    );
  } finally {
    closeSync(fd);
  }
}

if (import.meta.main) {
  try {
    const path = process.argv[2];
    if (!path || process.argv.length !== 3) throw new Error();
    console.log(JSON.stringify(summarize(readEvaluation(path))));
  } catch {
    console.error(invalid);
    process.exitCode = 1;
  }
}
