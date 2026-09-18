import { describe, expect, it } from "vite-plus/test";
import { courseEntryIdCandidates } from "./content-entry-id";

describe("course content entry ids", () => {
  it("falls back from route directory ids to index entries", () => {
    expect(courseEntryIdCandidates("test-course-a")).toEqual([
      "test-course-a",
      "test-course-a/index",
    ]);
    expect(courseEntryIdCandidates("test-course-a/week-01")).toEqual([
      "test-course-a/week-01",
      "test-course-a/week-01/index",
    ]);
  });

  it("keeps concrete page and assignment ids as the first lookup candidate", () => {
    expect(courseEntryIdCandidates("test-course-a/materials")[0]).toBe("test-course-a/materials");
    expect(courseEntryIdCandidates("test-course-a/week-01/packet-traces")[0]).toBe(
      "test-course-a/week-01/packet-traces",
    );
  });
});
