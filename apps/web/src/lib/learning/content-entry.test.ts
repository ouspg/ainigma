import { describe, expect, it } from "vite-plus/test";
import { canonicalCourseEntryId } from "./content-entry-id";

describe("course content entry ids", () => {
  it("gives directory index files their directory identity", () => {
    expect(canonicalCourseEntryId("test-course-a/index.mdx")).toBe("test-course-a");
    expect(canonicalCourseEntryId("test-course-a/week-01/index.md")).toBe("test-course-a/week-01");
  });

  it("keeps concrete page, assignment, and nested reading ids canonical", () => {
    expect(canonicalCourseEntryId("/test-course-a/materials.mdx/")).toBe("test-course-a/materials");
    expect(canonicalCourseEntryId("test-course-a/week-01/packet-traces")).toBe(
      "test-course-a/week-01/packet-traces",
    );
    expect(canonicalCourseEntryId("test-course-a/week-01/readings/packet-format.md")).toBe(
      "test-course-a/week-01/readings/packet-format",
    );
  });
});
