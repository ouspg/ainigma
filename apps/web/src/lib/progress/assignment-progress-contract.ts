import { z } from "astro/zod";
import { courseStatusSchema } from "../learning/course-grammar";

export const assignmentProgressSchema = z.object({
  assignmentId: z.uuid(),
  assignmentKey: z.string().min(1),
  assignmentVersion: z.string().min(1),
  completedSteps: z.array(z.string().min(1)),
  answerSubparts: z.array(z.string().min(1)),
  effectiveDeadline: z.iso.datetime({ offset: true }).nullable(),
  generationLocked: z.boolean(),
  status: courseStatusSchema,
});

export type AssignmentProgress = z.infer<typeof assignmentProgressSchema>;
