import { z } from "astro/zod";
import { stageKeySchema } from "../learning/identifier-schemas";
import type { TaskWorkspaceResponse } from "./contract";

const text = z.string().trim().min(1);

const questionSchema = z.strictObject({
  stageKey: stageKeySchema,
  question: text,
  description: text.optional(),
  hint: text.optional(),
  placeholder: text.optional(),
});

/** Authored presentation only. Answer keys and evaluation stay on the server. */
export const taskWorksheetSchema = z
  .strictObject({
    title: text,
    description: text,
    sections: z
      .array(
        z.strictObject({
          title: text,
          description: text.optional(),
          questions: z.array(questionSchema).min(1),
        }),
      )
      .min(1),
  })
  .superRefine((worksheet, context) => {
    const keys = new Set<string>();
    worksheet.sections.forEach((section, sectionIndex) => {
      section.questions.forEach((question, questionIndex) => {
        if (keys.has(question.stageKey)) {
          context.addIssue({
            code: "custom",
            path: ["sections", sectionIndex, "questions", questionIndex, "stageKey"],
            message: "Each worksheet question must name a distinct assignment subpart",
          });
        }
        keys.add(question.stageKey);
      });
    });
  });

export type TaskWorksheetDefinition = z.infer<typeof taskWorksheetSchema>;
export type TaskWorksheetQuestion = z.infer<typeof questionSchema>;

export function worksheetMatchesAnswers(
  worksheet: TaskWorksheetDefinition,
  answers: TaskWorkspaceResponse["answers"],
): boolean {
  const questionKeys = worksheet.sections.flatMap((section) =>
    section.questions.map((question) => question.stageKey),
  );
  const answerKeys = new Set(answers.map((answer) => answer.stageKey));
  return (
    questionKeys.length === answers.length &&
    answerKeys.size === answers.length &&
    questionKeys.every((key) => answerKeys.has(key))
  );
}
