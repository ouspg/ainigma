import { describe, expect, it } from "vite-plus/test";
import { taskWorksheetSchema, worksheetMatchesAnswers } from "./worksheet";

const worksheet = {
  title: "Document investigation",
  description: "Inspect your generated files.",
  sections: [
    { title: "PDF", questions: [{ stageKey: "pdf", question: "Which PDF is suspicious?" }] },
    { title: "Office", questions: [{ stageKey: "doc", question: "Which DOC is suspicious?" }] },
  ],
};

describe("authored assignment worksheets", () => {
  it("accepts presentation without optional hints or descriptions", () => {
    expect(taskWorksheetSchema.parse(worksheet)).toEqual(worksheet);
  });

  it("rejects duplicate answer bindings across sections", () => {
    expect(
      taskWorksheetSchema.safeParse({
        ...worksheet,
        sections: [worksheet.sections[0], worksheet.sections[0]],
      }).success,
    ).toBe(false);
  });

  it("rejects answer keys and empty prompts in the presentation", () => {
    for (const question of [
      { stageKey: "pdf", question: "Which PDF?", expectedAnswer: "secret.pdf" },
      { stageKey: "pdf", question: " " },
    ]) {
      expect(
        taskWorksheetSchema.safeParse({
          ...worksheet,
          sections: [{ title: "PDF", questions: [question] }],
        }).success,
      ).toBe(false);
    }
  });

  it("matches server answers by key independently of their order", () => {
    expect(
      worksheetMatchesAnswers(worksheet, [
        { stageKey: "doc", completed: true },
        { stageKey: "pdf", completed: false },
      ]),
    ).toBe(true);
  });

  it.each([["pdf"], ["pdf", "doc", "extra"], ["pdf", "other"], ["pdf", "pdf"]])(
    "rejects a missing, extra, unknown, or duplicate server answer: %j",
    (...keys) => {
      expect(
        worksheetMatchesAnswers(
          worksheet,
          keys.map((stageKey) => ({ stageKey, completed: false })),
        ),
      ).toBe(false);
    },
  );
});
