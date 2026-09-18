import { describe, expect, it } from "vite-plus/test";
import { mdxToJs } from "satteri";
import { satteriActivityOutline } from "./satteri-activity-outline";

describe("satteriActivityOutline", () => {
  it("records supported activity islands under their preceding heading", () => {
    const frontmatter: Record<string, unknown> = {};
    const result = mdxToJs(
      `## Observe\n\n<FlagChallenge assignmentKey="observe-network" />\n\n## Verify\n\n<MultipartLab assignmentKey="verify-network" />\n\n<Unsupported assignmentKey="ignored" />`,
      {
        data: {
          astro: {
            frontmatter,
            headings: [],
            localImagePaths: new Set(),
            remoteImagePaths: new Set(),
          },
        },
        mdastPlugins: [satteriActivityOutline],
      },
    );

    expect(result.data).toMatchObject({
      astro: {
        frontmatter: {
          activityOutline: [
            { headingIndex: 0, activityIds: ["observe-network"] },
            { headingIndex: 1, activityIds: ["verify-network"] },
          ],
        },
      },
    });
  });
});
