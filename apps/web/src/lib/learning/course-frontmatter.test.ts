import { describe, expect, it } from "vite-plus/test";
import { courseEntrySchema } from "./course-frontmatter";

const task = {
  kind: "task",
  order: 1,
  title: "Buffer overflow",
  summary: "Complete the challenge",
  estimatedMinutes: 120,
  points: 1,
};

describe("reading file frontmatter", () => {
  it("accepts attached files and defaults them to download-only", () => {
    const result = courseEntrySchema.parse({
      kind: "reading",
      order: 1,
      title: "Lab 3 remote targets",
      summary: "Reading summary",
      estimatedMinutes: 30,
      files: [{ id: "target-dockerfile", path: "assets/docker/Dockerfile" }],
    });
    expect(result.kind === "reading" && result.files).toEqual([
      {
        id: "target-dockerfile",
        path: "assets/docker/Dockerfile",
        preview: false,
      },
    ]);
  });
});

describe("assignment workspace frontmatter", () => {
  it("accepts a declarative workspace and defaults its answer kind", () => {
    const result = courseEntrySchema.parse({
      ...task,
      workspaces: [{ taskKey: "shellcoding-lab3-task-1" }],
    });
    expect(result.kind).toBe("task");
    if (result.kind === "task") {
      expect(result.workspaces).toEqual([
        {
          taskKey: "shellcoding-lab3-task-1",
          answerKind: "answer",
          placement: "after-content",
        },
      ]);
    }
  });

  it("allows footnoted pages to place the workspace inside authored content", () => {
    const result = courseEntrySchema.parse({
      ...task,
      workspaces: [{ taskKey: "shellcoding-lab3-task-1", placement: "inline" }],
    });
    expect(result.kind).toBe("task");
    if (result.kind === "task") expect(result.workspaces?.[0]?.placement).toBe("inline");
  });

  it("rejects invalid workspace identities and unsupported options", () => {
    expect(
      courseEntrySchema.safeParse({
        ...task,
        workspaces: [{ taskKey: "../other" }],
      }).success,
    ).toBe(false);
    expect(
      courseEntrySchema.safeParse({
        ...task,
        workspaces: [{ taskKey: "shellcoding-lab3-task-1", answerKind: "essay" }],
      }).success,
    ).toBe(false);
    expect(
      courseEntrySchema.safeParse({
        ...task,
        workspaces: [{ taskKey: "shellcoding-lab3-task-1", backend: "instance" }],
      }).success,
    ).toBe(false);
  });
});
