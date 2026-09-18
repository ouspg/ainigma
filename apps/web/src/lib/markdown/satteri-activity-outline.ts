import { defineMdastPlugin, type MdastVisitorContext } from "satteri";
import type { MdxJsxAttributeUnion, MdxJsxFlowElement } from "satteri";

const ACTIVITY_COMPONENTS = new Set(["FlagChallenge", "MultipartLab"]);

type ActivityOutlineEntry = {
  headingIndex: number;
  activityIds: string[];
};

type AstroPluginData = {
  astro?: {
    frontmatter: Record<string, unknown>;
  };
};

function getStringAttribute(
  attributes: readonly MdxJsxAttributeUnion[],
  name: string,
) {
  const attribute = attributes.find(
    (candidate) =>
      candidate.type === "mdxJsxAttribute" && candidate.name === name,
  );
  return typeof attribute?.value === "string" ? attribute.value : undefined;
}

function setActivityOutline(
  context: MdastVisitorContext,
  outline: ActivityOutlineEntry[],
) {
  const data = context.data as AstroPluginData;
  data.astro ??= { frontmatter: {} };
  data.astro.frontmatter.activityOutline = outline;
}

/**
 * Records learner activities under their nearest preceding heading. Sätteri parses
 * MDX in Rust but exposes typed MDAST visitors, so this stays aligned with Astro's
 * default MDX pipeline and can later be reused by the course compiler.
 */
export function satteriActivityOutline() {
  let headingIndex = -1;
  const activityIdsByHeading = new Map<number, string[]>();

  function recordActivity(
    node: Readonly<MdxJsxFlowElement>,
    context: MdastVisitorContext,
  ) {
    if (!node.name || !ACTIVITY_COMPONENTS.has(node.name) || headingIndex < 0)
      return;

    const activityId = getStringAttribute(node.attributes, "taskId");
    if (!activityId) return;

    const activityIds = activityIdsByHeading.get(headingIndex) ?? [];
    activityIds.push(activityId);
    activityIdsByHeading.set(headingIndex, activityIds);
    setActivityOutline(
      context,
      Array.from(activityIdsByHeading, ([index, ids]) => ({
        headingIndex: index,
        activityIds: ids,
      })),
    );
  }

  return defineMdastPlugin({
    name: "ainigma-activity-outline",
    heading() {
      headingIndex += 1;
    },
    mdxJsxFlowElement: recordActivity,
  });
}
