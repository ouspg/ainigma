import { describe, expect, it } from "vite-plus/test";
import { releaseOverview } from "./history.ts";

type Release = Parameters<typeof releaseOverview>[0];

function task(key: string, previous: string | null, version: string): Release["tasks"][number] {
  return {
    task_key: key,
    task_id: key,
    version,
    previous_version: previous,
    image_digest: "a".repeat(64),
    points: 100,
    rate_limit_enabled: true,
    max_concurrent_sessions: 1,
    bucket_capacity: 8,
    refill_tokens: 6,
    refill_period_seconds: 60,
    rolling_hour_limit: 60,
  };
}

const release: Release = {
  track_key: "example-track",
  release_id: "current",
  previous_release_id: "earlier",
  published_at: "2026-01-02T00:00:00Z",
  duration_seconds: 3600,
  ticket_ttl_seconds: 300,
  version_digest: "b".repeat(64),
  source_revision: "c".repeat(40),
  tasks: [
    task("stable", "1.0.0", "1.0.0"),
    task("new", null, "1.0.0"),
    task("changed", "1.0.0", "1.1.0"),
  ],
  removed: ["old"],
};

describe("release overview", () => {
  it("counts selectable challenges and lists removals separately", () => {
    const result = releaseOverview(release);
    expect(result.summary).toBe("3 challenges · 1 updated · 1 added · 1 removed · 1 unchanged");
    expect(result.updated).toEqual([release.tasks[2]]);
    expect(result.added).toEqual([release.tasks[1]]);
    expect(result.unchanged).toEqual([release.tasks[0]]);
  });

  it("does not imply changes when there is no visible predecessor", () => {
    const first = {
      ...release,
      previous_release_id: null,
      tasks: [task("original", null, "1.0.0")],
      removed: [],
    };
    expect(releaseOverview(first).summary).toBe("1 challenge");
    expect(releaseOverview(first).added).toEqual([]);
  });
});
