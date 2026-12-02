import { describe, expect, it } from "vite-plus/test";
import { getMessages } from "../../lib/i18n";
import { taskPageStatusPresentation } from "./TaskPageStatusIsland";

describe("assignment page status", () => {
  const copy = getMessages("en");

  it("uses the overall assignment progress states", () => {
    expect(taskPageStatusPresentation("not-started", copy)).toEqual({
      label: "Not started",
      variant: "neutral",
    });
    expect(taskPageStatusPresentation("in-progress", copy)).toEqual({
      label: "In progress",
      variant: "accent",
    });
    expect(taskPageStatusPresentation("completed", copy)).toEqual({
      label: "Completed",
      variant: "success",
    });
  });

  it("does not misreport loading or unavailable data as not started", () => {
    expect(taskPageStatusPresentation("loading", copy).label).not.toBe("Not started");
    expect(taskPageStatusPresentation("unavailable", copy)).toEqual({
      label: copy.taskWorkspace.state.unavailable,
      variant: "error",
    });
  });
});
