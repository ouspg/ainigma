import { readFileSync } from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";
import { describe, expect, it } from "vite-plus/test";
import {
  COURSE_DEFINITION_KEY_PATTERN_SOURCE,
  COURSE_OFFERING_KEY_PATTERN_SOURCE,
} from "./identifiers";
import {
  isCourseDefinitionKey,
  isCourseDefinitionReleaseId,
  isCourseDefinitionSlug,
  isCourseOfferingKey,
} from "./identifiers";

const repoRoot = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "../../../../../");
const schemaPath = (...segments: string[]) =>
  path.join(repoRoot, "supabase", "schemas", ...segments);

describe("course identifier grammar", () => {
  it("accepts the supported course identifier examples", () => {
    expect(isCourseOfferingKey("test-course-a-local")).toBe(true);
    expect(isCourseDefinitionKey("test-course-a")).toBe(true);
    expect(isCourseDefinitionSlug("test-course-a")).toBe(true);
    expect(isCourseDefinitionReleaseId("60000000-0000-0000-0000-000000000001")).toBe(true);
  });

  it("keeps frontend identifier patterns aligned with database constraints", () => {
    const workflowTypes = readFileSync(schemaPath("01_course_workflow_types.sql"), "utf8");
    const courseOfferings = readFileSync(schemaPath("10_course_offerings.sql"), "utf8");

    expect(workflowTypes).toContain(`value ~ '${COURSE_DEFINITION_KEY_PATTERN_SOURCE}'`);
    expect(courseOfferings).toContain(`offering_key ~ '${COURSE_OFFERING_KEY_PATTERN_SOURCE}'`);
  });
});
