import { describe, expect, it } from "vite-plus/test";
import { assignmentWorksheetSchema, worksheetMatchesAnswers } from "./worksheet";

const worksheet = {
  title: "Document investigation",
  description: "Inspect your generated files.",
  sections: [
    { title: "PDF", questions: [{ subpartKey: "pdf", question: "Which PDF is suspicious?" }] },
    { title: "Office", questions: [{ subpartKey: "doc", question: "Which DOC is suspicious?" }] },
  ],
};

describe("authored assignment worksheets", () => {
  it("accepts presentation without optional hints or descriptions", () => {
    expect(assignmentWorksheetSchema.parse(worksheet)).toEqual(worksheet);
  });

  it("rejects duplicate answer bindings across sections", () => {
    expect(
      assignmentWorksheetSchema.safeParse({
        ...worksheet,
        sections: [worksheet.sections[0], worksheet.sections[0]],
      }).success,
    ).toBe(false);
  });

  it("rejects answer keys and empty prompts in the presentation", () => {
    for (const question of [
      { subpartKey: "pdf", question: "Which PDF?", expectedAnswer: "secret.pdf" },
      { subpartKey: "pdf", question: " " },
    ]) {
      expect(
        assignmentWorksheetSchema.safeParse({
          ...worksheet,
          sections: [{ title: "PDF", questions: [question] }],
        }).success,
      ).toBe(false);
    }
  });

  it("matches server answers by key independently of their order", () => {
    expect(
      worksheetMatchesAnswers(worksheet, [
        { subpartKey: "doc", completed: true },
        { subpartKey: "pdf", completed: false },
      ]),
    ).toBe(true);
  });

  it.each([["pdf"], ["pdf", "doc", "extra"], ["pdf", "other"], ["pdf", "pdf"]])(
    "rejects a missing, extra, unknown, or duplicate server answer: %j",
    (...keys) => {
      expect(
        worksheetMatchesAnswers(
          worksheet,
          keys.map((subpartKey) => ({ subpartKey, completed: false })),
        ),
      ).toBe(false);
    },
  );
});
