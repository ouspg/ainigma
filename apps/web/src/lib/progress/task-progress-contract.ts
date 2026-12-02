import { z } from "astro/zod";
import { courseStatusSchema } from "../learning/course-grammar";

export const taskProgressSchema = z.object({
  taskId: z.uuid(),
  taskKey: z.string().min(1),
  taskVersion: z.string().min(1),
  completedSteps: z.array(z.string().min(1)),
  answerStages: z.array(z.string().min(1)),
  effectiveDeadline: z.iso.datetime({ offset: true }).nullable(),
  generationLocked: z.boolean(),
  status: courseStatusSchema,
});

export type TaskProgress = z.infer<typeof taskProgressSchema>;
