import { assert, describe, expect, it } from "vite-plus/test";
import { createSampleReleases } from "./scoreboard-samples.ts";
import { scoreboardGroups, validateScoreboard, type ScoreboardRelease } from "./scoreboard.ts";

const sampleReleases = createSampleReleases();
const final = { assisted: false, result: "final", taskId: "" } as const;
const otherId = "00000000-0000-4000-8000-000000000001";

function fixture() {
  const [current, previous] = sampleReleases;
  const cohort = current?.cohorts[0];
  const first = cohort?.runs.find((run) => run.rank === 1);
  const third = cohort?.runs.find((run) => run.rank === 3);
  assert(current && previous && cohort && first && third);
  return { current, previous, cohort, first, third };
}

describe("scoreboard groups", () => {
  it("keeps release results isolated when the selection stays the same", () => {
    const { current, previous } = fixture();
    for (const release of [current, previous]) {
      const runs = scoreboardGroups(release, final).flatMap((group) => group.runs);
      expect([...new Set(runs.map((run) => run.release_id))]).toEqual([release.release_id]);
    }
  });

  it("preserves competition ties and keeps ranks from a partial result", () => {
    const { current, cohort, first, third } = fixture();
    const release: ScoreboardRelease = { ...current, cohorts: [cohort] };
    const ranks = (data: ScoreboardRelease) =>
      scoreboardGroups(data, final).flatMap((group) => group.runs.map((run) => run.rank));
    expect(ranks(release).slice(0, 3)).toEqual([1, 1, 3]);

    const partial = { ...release, cohorts: [{ ...cohort, runs: [first, third] }] };
    expect(() => validateScoreboard([partial])).not.toThrow();
    expect(ranks(partial)).toEqual([1, 3]);
  });

  it("preserves separate cohorts for each effective limit and brief access policy", () => {
    const { current, cohort, first } = fixture();
    const shorter = {
      ...cohort,
      duration_seconds: cohort.duration_seconds / 2,
      runs: [{ ...first, run_id: otherId }],
    };
    const groups = scoreboardGroups(
      { ...current, cohorts: [...current.cohorts, shorter] },
      { ...final, taskId: cohort.task.task_id },
    );
    expect(new Set(groups.map((group) => group.task.task_id))).toEqual(
      new Set([cohort.task.task_id]),
    );
    expect(groups).toHaveLength(4);
    expect(new Set(groups.map((group) => group.duration_seconds)).size).toBe(2);
    expect(new Set(groups.map((group) => group.token_limit)).size).toBe(2);
    expect(new Set(groups.map((group) => group.brief_access))).toEqual(
      new Set(["at_readiness", "before_readiness"]),
    );
  });

  it("separates assistance and result states and omits empty cohorts", () => {
    const { current, cohort } = fixture();
    const task = { ...final, taskId: cohort.task.task_id };
    const assisted = scoreboardGroups(current, { ...task, assisted: true });
    expect(assisted).toHaveLength(1);
    expect(assisted[0]).toMatchObject({ assisted: true });
    expect(new Set(assisted.flatMap((group) => group.runs.map((run) => run.rank)))).toEqual(
      new Set([null]),
    );
    expect(scoreboardGroups(current, task).every((group) => !group.assisted)).toBe(true);

    for (const [result, status] of [
      ["provisional", "running"],
      ["cancelled", "cancelled"],
    ] as const) {
      const groups = scoreboardGroups(current, { ...task, result });
      expect(groups).toHaveLength(1);
      expect(new Set(groups.flatMap((group) => group.runs.map((run) => run.status)))).toEqual(
        new Set([status]),
      );
      expect(groups.flatMap((group) => group.runs).every((run) => run.rank === null)).toBe(true);
    }
    expect(scoreboardGroups(current, { ...task, taskId: "missing" })).toEqual([]);
  });
});

describe("scoreboard validation", () => {
  it("accepts the published sample data", () => {
    expect(() => validateScoreboard(sampleReleases)).not.toThrow();
  });

  it.each([
    ["another release", { release_id: otherId }],
    ["another task", { task_id: otherId }],
    ["a different point ceiling", { max_points: 999 }],
    ["a missing final rank", { rank: null }],
    ["a ranked provisional result", { status: "running" }],
    ["a ranked cancellation", { status: "cancelled" }],
  ] as const)("rejects a run with %s", (_description, change) => {
    const { current, cohort, first } = fixture();
    expect(() =>
      validateScoreboard([
        { ...current, cohorts: [{ ...cohort, runs: [{ ...first, ...change }] }] },
      ]),
    ).toThrow();
  });

  it("rejects duplicate run IDs across cohorts", () => {
    const { current, cohort, first } = fixture();
    expect(() =>
      validateScoreboard([
        {
          ...current,
          cohorts: [
            { ...cohort, runs: [first] },
            { ...cohort, token_limit: cohort.token_limit * 2, runs: [first] },
          ],
        },
      ]),
    ).toThrow();
  });
});
