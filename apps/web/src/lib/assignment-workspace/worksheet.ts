import { z } from "astro/zod";
import { subpartKeySchema } from "../learning/identifier-schemas";
import type { AssignmentWorkspaceResponse } from "./contract";

const text = z.string().trim().min(1);

const questionSchema = z.strictObject({
  subpartKey: subpartKeySchema,
  question: text,
  description: text.optional(),
  hint: text.optional(),
  placeholder: text.optional(),
});

/** Authored presentation only. Answer keys and evaluation stay on the server. */
export const assignmentWorksheetSchema = z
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
        if (keys.has(question.subpartKey)) {
          context.addIssue({
            code: "custom",
            path: ["sections", sectionIndex, "questions", questionIndex, "subpartKey"],
            message: "Each worksheet question must name a distinct assignment subpart",
          });
        }
        keys.add(question.subpartKey);
      });
    });
  });

export type AssignmentWorksheetDefinition = z.infer<typeof assignmentWorksheetSchema>;
export type AssignmentWorksheetQuestion = z.infer<typeof questionSchema>;

export function worksheetMatchesAnswers(
  worksheet: AssignmentWorksheetDefinition,
  answers: AssignmentWorkspaceResponse["answers"],
): boolean {
  const questionKeys = worksheet.sections.flatMap((section) =>
    section.questions.map((question) => question.subpartKey),
  );
  const answerKeys = new Set(answers.map((answer) => answer.subpartKey));
  return (
    questionKeys.length === answers.length &&
    answerKeys.size === answers.length &&
    questionKeys.every((key) => answerKeys.has(key))
  );
}
