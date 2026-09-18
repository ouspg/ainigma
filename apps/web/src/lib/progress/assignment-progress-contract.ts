import { z } from "astro/zod";
import { courseStatuses } from "../learning/course-grammar";

export const assignmentProgressSchema = z.object({
  assignmentId: z.uuid(),
  assignmentKey: z.string().min(1),
  assignmentVersion: z.string().min(1),
  completedSteps: z.array(z.string().min(1)),
  status: z.enum(courseStatuses),
});

export type AssignmentProgress = z.infer<typeof assignmentProgressSchema>;
