import type { components } from "@ainigma/range-client";
import { uuid } from "./format.ts";

type Schema = components["schemas"];
export type ScoreboardRelease = Schema["ReleaseRevision"];
export type ScoreboardRun = Schema["Standing"];
export type ScoreboardStandings = Schema["Standings"];
export type ScoreboardTask = ScoreboardRelease["tasks"][number];

export type ResultGroup = "ranked" | "provisional" | "cancelled";

const zonedDateTime = /^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(?:\.\d+)?(?:Z|[+-]\d{2}:\d{2})$/i;

export function scoreboardResults(standings: ScoreboardStandings, taskId: string) {
  function group(rows: readonly ScoreboardRun[], releaseTotal: number) {
    return {
      rows: taskId ? rows.filter((run) => run.task_id === taskId) : rows,
      releaseTotal,
      bounded: releaseTotal > rows.length,
    };
  }
  return {
    ranked: group(standings.runs, standings.total_ranked),
    provisional: group(standings.provisional, standings.total_provisional),
    cancelled: group(standings.cancelled, standings.total_cancelled),
  };
}

function validateRows(
  rows: readonly ScoreboardRun[],
  group: ResultGroup,
  releaseId: string,
  tasks: ReadonlyMap<string, ScoreboardTask>,
  runIds: Set<string>,
) {
  for (const run of rows) {
    const task = tasks.get(run.task_id);
    const invalidRank = run.rank === null || !Number.isSafeInteger(run.rank) || run.rank < 1;
    if (
      !uuid.test(run.run_id) ||
      runIds.has(run.run_id) ||
      run.release_id !== releaseId ||
      task === undefined ||
      typeof run.started_at !== "string" ||
      !zonedDateTime.test(run.started_at) ||
      !Number.isFinite(Date.parse(run.started_at)) ||
      run.max_points !== task.points ||
      !Number.isFinite(run.points) ||
      run.points < 0 ||
      run.points > run.max_points ||
      (group === "ranked"
        ? invalidRank || (run.status !== "completed" && run.status !== "expired")
        : run.rank !== null ||
          (group === "provisional" ? run.status !== "running" : run.status !== "cancelled"))
    )
      throw new Error("Inconsistent scoreboard run");
    runIds.add(run.run_id);
  }
}

export function validateScoreboard(
  release: ScoreboardRelease,
  standings: ScoreboardStandings,
): void {
  if (
    !uuid.test(release.release_id) ||
    !Number.isFinite(Date.parse(release.published_at)) ||
    !Array.isArray(release.tasks) ||
    !release.tasks.length ||
    !Array.isArray(standings.runs) ||
    !Array.isArray(standings.provisional) ||
    !Array.isArray(standings.cancelled) ||
    !Number.isSafeInteger(standings.total_ranked) ||
    !Number.isSafeInteger(standings.total_provisional) ||
    !Number.isSafeInteger(standings.total_cancelled) ||
    standings.total_ranked < standings.runs.length ||
    standings.total_provisional < standings.provisional.length ||
    standings.total_cancelled < standings.cancelled.length
  )
    throw new Error("Invalid scoreboard response");

  const tasks = new Map<string, ScoreboardTask>();
  for (const task of release.tasks) {
    if (
      !uuid.test(task.task_id) ||
      tasks.has(task.task_id) ||
      !Number.isSafeInteger(task.points) ||
      task.points < 0
    )
      throw new Error("Invalid scoreboard assignment");
    tasks.set(task.task_id, task);
  }

  const runIds = new Set<string>();
  validateRows(standings.runs, "ranked", release.release_id, tasks, runIds);
  validateRows(standings.provisional, "provisional", release.release_id, tasks, runIds);
  validateRows(standings.cancelled, "cancelled", release.release_id, tasks, runIds);
}

export function scoreboardGroups(release: ScoreboardRelease, rows: readonly ScoreboardRun[]) {
  const byTask = Map.groupBy(rows, (run) => run.task_id);
  return release.tasks.flatMap((task) => {
    const runs = byTask.get(task.task_id);
    return runs ? [{ task, runs }] : [];
  });
}
