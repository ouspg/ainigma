import { describe, expect, it } from "vite-plus/test";
import { bannerAnnouncement } from "./useAnnounceWhenShown";

describe("assignment banner announcements", () => {
  it("leaves a banner present on load to the page reading", () => {
    expect(bannerAnnouncement(undefined, "Task completed")).toBeNull();
  });

  it("announces a banner that appears or changes after load", () => {
    expect(bannerAnnouncement(null, "Flag accepted")).toBe("Flag accepted");
    expect(bannerAnnouncement("Part completed", "Task completed")).toBe("Task completed");
  });

  it("does not repeat an unchanged banner or announce its removal", () => {
    expect(bannerAnnouncement("Flag accepted", "Flag accepted")).toBeNull();
    expect(bannerAnnouncement("Flag accepted", null)).toBeNull();
  });
});
