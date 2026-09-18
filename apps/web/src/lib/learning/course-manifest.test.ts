import { describe, expect, it } from "vite-plus/test";
import { buildCourseDefinitions } from "../../../scripts/build-course-manifest";
import { courseEntrySchema } from "./course-frontmatter";

describe("course manifest identity", () => {
  it("keeps the authored identity independent from the directory and route slug", () => {
    const definitions = buildCourseDefinitions([
      {
        sourcePath: "renamed-course-directory/index.mdx",
        data: courseEntrySchema.parse({
          kind: "course",
          courseDefinitionKey: "stable-course-definition",
          catalogOrder: 1,
          code: "TEST1000",
          navMark: "TST",
          tone: "blue",
          title: "Renamed course",
          summary: "The directory is not its durable identity.",
        }),
      },
    ]);

    expect(definitions[0]?.courseDefinitionSlug).toBe("renamed-course-directory");
    expect(definitions[0]?.courseDefinitionKey).toBe("stable-course-definition");
  });
});
