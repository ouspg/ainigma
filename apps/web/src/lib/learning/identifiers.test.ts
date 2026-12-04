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

  it("keeps frontend identifier patterns aligned with the database domains", () => {
    const workflowTypes = readFileSync(
      schemaPath("core", "01_offering_workflow_types.sql"),
      "utf8",
    );
    const domainPattern = (domain: string) =>
      new RegExp(
        `create domain private\\.${domain} as text\\s+check \\(\\s+value ~ '([^']+)'`,
      ).exec(workflowTypes)?.[1];

    expect(domainPattern("track_key")).toBe(COURSE_DEFINITION_KEY_PATTERN_SOURCE);
    expect(domainPattern("offering_key")).toBe(COURSE_OFFERING_KEY_PATTERN_SOURCE);
  });
});
