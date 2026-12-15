import type { components } from "@ainigma/range-client";
import { uuid } from "./format.ts";
import type { TokenPrice } from "./pricing/estimate.ts";

// Never use fictional results as a fallback for an unavailable live source.
export const scoreboardPreview = import.meta.env.DEV || import.meta.env.MODE === "demo";

type Schema = components["schemas"];
export type Standing = Schema["Standing"];

export type ScoreboardRun = Standing & {
  evaluation: { provider: string; model: string; harness: string; effort: string | null };
  price: TokenPrice;
};

// The current standings API supplies the rows. The scoreboard also needs
// the effective conditions and assistance recorded for each comparison group.
export type ScoreboardCohort = {
  task: Pick<Schema["VersionedTask"], "task_id" | "task_key" | "version" | "points">;
  duration_seconds: number;
  token_limit: number;
  brief_access: "at_readiness" | "before_readiness";
  assisted: boolean;
  runs: readonly ScoreboardRun[];
};
export type ScoreboardRelease = Pick<Schema["ReleaseRevision"], "release_id" | "published_at"> & {
  cohorts: readonly ScoreboardCohort[];
};

export type ResultGroup = "final" | "provisional" | "cancelled";

type Selection = { assisted: boolean; result: ResultGroup; taskId: string };

export function resultGroup(status: Standing["status"]): ResultGroup {
  switch (status) {
    case "completed":
    case "expired":
      return "final";
    case "running":
      return "provisional";
    case "cancelled":
      return "cancelled";
  }
}

// Reject an inconsistent snapshot as a unit. Ranks and scores belong to the
// source, including competition ties and any gaps in the supplied ranks.
export function validateScoreboard(releases: readonly ScoreboardRelease[]): void {
  const seenReleases = new Set<string>();
  const seenRuns = new Set<string>();
  for (const release of releases) {
    if (
      !uuid.test(release.release_id) ||
      seenReleases.has(release.release_id) ||
      !Number.isFinite(Date.parse(release.published_at))
    )
      throw new Error("Invalid scoreboard release");
    seenReleases.add(release.release_id);
    const groups = new Set<string>();
    for (const cohort of release.cohorts) {
      const { task, assisted, duration_seconds, token_limit, brief_access } = cohort;
      const key = JSON.stringify([
        task.task_id,
        duration_seconds,
        token_limit,
        brief_access,
        assisted,
      ]);
      if (groups.has(key)) throw new Error("Duplicate comparison group");
      groups.add(key);
      for (const run of cohort.runs) {
        const ranked = !assisted && resultGroup(run.status) === "final";
        if (
          !uuid.test(run.run_id) ||
          seenRuns.has(run.run_id) ||
          run.release_id !== release.release_id ||
          run.task_id !== task.task_id ||
          run.max_points !== task.points ||
          (ranked
            ? run.rank === null || !Number.isSafeInteger(run.rank) || run.rank < 1
            : run.rank !== null)
        )
          throw new Error("Inconsistent scoreboard run");
        seenRuns.add(run.run_id);
      }
    }
  }
}

export function scoreboardGroups(
  release: ScoreboardRelease,
  selection: Selection,
): ScoreboardCohort[] {
  return release.cohorts.flatMap((cohort) => {
    if (
      cohort.assisted !== selection.assisted ||
      (selection.taskId && cohort.task.task_id !== selection.taskId)
    )
      return [];
    const runs = cohort.runs.filter((run) => resultGroup(run.status) === selection.result);
    return runs.length ? [{ ...cohort, runs }] : [];
  });
}
