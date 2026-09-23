import { describe, expect, it } from "vite-plus/test";
import { getMessages } from "../../lib/i18n";
import { assignmentPageStatusPresentation } from "./AssignmentPageStatusIsland";

describe("assignment page status", () => {
  const copy = getMessages("en");

  it("uses the overall assignment progress states", () => {
    expect(assignmentPageStatusPresentation("not-started", copy)).toEqual({
      label: "Not started",
      variant: "neutral",
    });
    expect(assignmentPageStatusPresentation("in-progress", copy)).toEqual({
      label: "In progress",
      variant: "accent",
    });
    expect(assignmentPageStatusPresentation("completed", copy)).toEqual({
      label: "Completed",
      variant: "success",
    });
  });

  it("does not misreport loading or unavailable data as not started", () => {
    expect(assignmentPageStatusPresentation("loading", copy).label).not.toBe("Not started");
    expect(assignmentPageStatusPresentation("unavailable", copy)).toEqual({
      label: copy.assignmentWorkspace.state.unavailable,
      variant: "error",
    });
  });
});
