import { describe, expect, it } from "vite-plus/test";
import {
  filterScoreboardRuns,
  scoreboardGroups,
  scoreboardResults,
  validateScoreboard,
  type ScoreboardRelease,
  type ScoreboardRun,
  type ScoreboardStandings,
} from "./scoreboard.ts";

const releaseId = "00000000-0000-4000-8000-000000000001";
const taskId = "00000000-0000-4000-8000-000000000002";
const otherTaskId = "00000000-0000-4000-8000-000000000003";

function release(): ScoreboardRelease {
  return {
    release_id: releaseId,
    published_at: "2026-12-16T12:00:00Z",
    tasks: [
      { task_id: taskId, task_key: "fixture-one", version: "1.0.0", points: 100 },
      { task_id: otherTaskId, task_key: "fixture-two", version: "1.1.0", points: 50 },
    ],
  } as ScoreboardRelease;
}

function run(
  id: string,
  task: string,
  status: ScoreboardRun["status"],
  rank: number | null,
): ScoreboardRun {
  return {
    run_id: id,
    release_id: releaseId,
    task_id: task,
    rank,
    status,
    started_at: "2026-12-16T13:15:00.123456+01:00",
    max_points: task === taskId ? 100 : 50,
    points: rank === 1 ? 100 : 0,
  } as ScoreboardRun;
}

function standings(): ScoreboardStandings {
  return {
    runs: [
      run("00000000-0000-4000-8000-000000000011", taskId, "completed", 1),
      run("00000000-0000-4000-8000-000000000012", taskId, "expired", 1),
    ],
    provisional: [run("00000000-0000-4000-8000-000000000013", otherTaskId, "running", null)],
    cancelled: [run("00000000-0000-4000-8000-000000000014", taskId, "cancelled", null)],
    total_ranked: 2,
    total_provisional: 1,
    total_cancelled: 1,
  };
}

describe("live scoreboard data", () => {
  it("groups API rows by their release assignment and preserves server ranks", () => {
    const data = standings();
    const groups = scoreboardGroups(release(), scoreboardResults(data, taskId).ranked.rows);
    expect(groups).toHaveLength(1);
    expect(groups[0]?.task.task_key).toBe("fixture-one");
    expect(groups[0]?.runs.map((entry) => entry.rank)).toEqual([1, 1]);
  });

  it("selects only the requested status without inventing assignment settings", () => {
    expect(
      scoreboardGroups(release(), scoreboardResults(standings(), "").provisional.rows),
    ).toMatchObject([{ task: { task_key: "fixture-two" }, runs: [{ status: "running" }] }]);
    expect(
      scoreboardGroups(release(), scoreboardResults(standings(), taskId).cancelled.rows),
    ).toMatchObject([{ task: { task_key: "fixture-one" }, runs: [{ status: "cancelled" }] }]);
  });

  it("counts returned runs for the selected assignment in every status", () => {
    const data = standings();
    const filtered = scoreboardResults(data, taskId);
    expect(filtered.ranked.rows).toEqual(data.runs);
    expect(filtered.provisional).toEqual({ rows: [], releaseTotal: 1, bounded: false });
    expect(filtered.cancelled.rows).toEqual(data.cancelled);
    expect(scoreboardResults(data, otherTaskId).provisional.rows).toEqual(data.provisional);
  });

  it("distinguishes an empty filtered page from an exact zero when results are bounded", () => {
    const data = standings();
    data.total_ranked = 101;
    expect(scoreboardResults(data, "").ranked).toEqual({
      rows: data.runs,
      releaseTotal: 101,
      bounded: true,
    });
    expect(scoreboardResults(data, otherTaskId).ranked).toEqual({
      rows: [],
      releaseTotal: 101,
      bounded: true,
    });
  });

  it("matches visible configuration fields and leaves unavailable runs in unfiltered results", () => {
    const data = standings();
    const [first, second] = data.runs;
    const configuration = { model: "Model A", harness: "Harness B" };
    const explicitEffort = { ...first!, configuration: { ...configuration, effort: "high" } };
    const providerDefault = { ...second!, configuration };
    const rows = [explicitEffort, providerDefault, ...data.provisional];
    expect(filterScoreboardRuns(rows, "HArNeSS model A", "default")).toEqual([
      explicitEffort,
      providerDefault,
    ]);
    expect(filterScoreboardRuns(rows, "HArNeSS model A HiGh", "default")).toEqual([explicitEffort]);
    expect(filterScoreboardRuns(rows, "model A provider default", "default")).toEqual([
      providerDefault,
    ]);
    expect(filterScoreboardRuns(rows, "unavailable", "default")).toEqual([]);
    expect(filterScoreboardRuns(rows, "  ", "default")).toEqual(rows);
  });

  it("sorts measured zero before unknown values without rewriting server ranks or ties", () => {
    const [first, second] = standings().runs;
    const unknown = { ...first!, input_tokens: null };
    const zero = { ...second!, input_tokens: 0 };
    const tied = { ...first!, input_tokens: 0, rank: 3 };
    const rows = [unknown, zero, tied];
    expect(filterScoreboardRuns(rows, "", "input")).toEqual([zero, tied, unknown]);
    expect(rows.map((run) => run.rank)).toEqual([1, 1, 3]);
  });

  it("accepts bounded API pages while preserving release-wide totals", () => {
    const data = standings();
    data.total_ranked = 101;
    expect(() => validateScoreboard(release(), data)).not.toThrow();
  });

  it.each([
    ["a different release", { release_id: "00000000-0000-4000-8000-000000000099" }],
    ["an unknown assignment", { task_id: "00000000-0000-4000-8000-000000000099" }],
    ["a missing start time", { started_at: undefined }],
    ["an invalid start time", { started_at: "2026-13-16T12:15:00Z" }],
    ["a start time without a timezone", { started_at: "2026-12-16T12:15:00" }],
    ["the wrong point ceiling", { max_points: 999 }],
    ["a running row in ranked results", { status: "running" }],
    ["a cancelled row in ranked results", { status: "cancelled" }],
  ] as const)("rejects %s", (_label, change) => {
    const data = standings();
    data.runs[0] = { ...data.runs[0]!, ...change } as ScoreboardRun;
    expect(() => validateScoreboard(release(), data)).toThrow();
  });

  it("rejects a rank on a provisional row", () => {
    const data = standings();
    data.provisional[0] = { ...data.provisional[0]!, rank: 1 };
    expect(() => validateScoreboard(release(), data)).toThrow();
  });

  it("rejects duplicate run IDs across returned result groups", () => {
    const data = standings();
    data.provisional[0] = { ...data.provisional[0]!, run_id: data.runs[0]!.run_id };
    expect(() => validateScoreboard(release(), data)).toThrow();
  });
});
