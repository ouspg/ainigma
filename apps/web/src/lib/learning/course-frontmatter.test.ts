import { describe, expect, it } from "vite-plus/test";
import { courseEntrySchema } from "./course-frontmatter";

const assignment = {
  kind: "assignment",
  order: 1,
  title: "Buffer overflow",
  summary: "Complete the challenge",
  estimatedMinutes: 120,
  points: 1,
};

describe("assignment workspace frontmatter", () => {
  it("accepts a declarative workspace and defaults its answer kind", () => {
    const result = courseEntrySchema.parse({
      ...assignment,
      workspace: { assignmentKey: "shellcoding-lab3-task-1" },
    });
    expect(result.kind).toBe("assignment");
    if (result.kind === "assignment") {
      expect(result.workspace).toEqual({
        assignmentKey: "shellcoding-lab3-task-1",
        answerKind: "answer",
        placement: "after-content",
      });
    }
  });

  it("allows footnoted pages to place the workspace inside authored content", () => {
    const result = courseEntrySchema.parse({
      ...assignment,
      workspace: { assignmentKey: "shellcoding-lab3-task-1", placement: "inline" },
    });
    expect(result.kind).toBe("assignment");
    if (result.kind === "assignment") expect(result.workspace?.placement).toBe("inline");
  });

  it("rejects invalid workspace identities and unsupported options", () => {
    expect(
      courseEntrySchema.safeParse({ ...assignment, workspace: { assignmentKey: "../other" } })
        .success,
    ).toBe(false);
    expect(
      courseEntrySchema.safeParse({
        ...assignment,
        workspace: { assignmentKey: "shellcoding-lab3-task-1", answerKind: "essay" },
      }).success,
    ).toBe(false);
    expect(
      courseEntrySchema.safeParse({
        ...assignment,
        workspace: { assignmentKey: "shellcoding-lab3-task-1", backend: "instance" },
      }).success,
    ).toBe(false);
  });
});
