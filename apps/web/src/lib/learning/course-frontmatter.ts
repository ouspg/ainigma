import { z } from "astro/zod";
import type { ExternalUrl } from "../external-links";
import { taskKeySchema } from "./identifier-schemas.ts";
import { courseToneSchema } from "./course-grammar.ts";
import { courseDefinitionKeySchema } from "./identifier-schemas.ts";

const externalUrlSchema = z
  .url()
  .refine((value) => value.startsWith("https://"), "External URLs must use HTTPS")
  .transform((value): ExternalUrl => value as ExternalUrl);

const orderedWeekContentFields = {
  order: z.number().int().nonnegative(),
  title: z.string(),
  navLabel: z.string().optional(),
  summary: z.string(),
  estimatedMinutes: z.number().int().nonnegative(),
} as const;

const taskFileSchema = z.strictObject({
  id: z.string().regex(/^[a-z0-9][a-z0-9._-]*$/),
  // Authored paths are resolved below the task's week/assets directory;
  // the generator owns the separate streamed download URL.
  path: z.string().regex(/^(?!\/)(?!.*(?:^|\/)\.\.(?:\/|$))[A-Za-z0-9._/-]+$/),
  label: z.string().min(1).optional(),
  language: z
    .string()
    // Preserve the author's display casing; Shiki normalization is separate.
    .regex(/^[A-Za-z0-9][A-Za-z0-9_-]*$/)
    .optional(),
  // Task files are download-only unless an author explicitly opts into
  // a bounded, syntax-highlighted text preview.
  preview: z.boolean().default(false),
});

const taskWorkspaceSchema = z.strictObject({
  taskKey: taskKeySchema,
  answerKind: z.enum(["answer", "flag"]).default("answer"),
  placement: z.enum(["after-content", "inline"]).default("after-content"),
  navLabel: z.string().trim().min(1).optional(),
});

const taskWorkspacesSchema = z
  .array(taskWorkspaceSchema)
  .min(1)
  .superRefine((workspaces, context) => {
    const keys = new Set<string>();
    workspaces.forEach((workspace, index) => {
      if (keys.has(workspace.taskKey)) {
        context.addIssue({
          code: "custom",
          path: [index, "taskKey"],
          message: "Assignment workspaces must have distinct keys",
        });
      }
      keys.add(workspace.taskKey);
      if (workspaces.length > 1 && !workspace.navLabel) {
        context.addIssue({
          code: "custom",
          path: [index, "navLabel"],
          message: "Each part of a multi-workspace assignment needs a navigation label",
        });
      }
      if (workspaces.length > 1 && workspace.placement !== "inline") {
        context.addIssue({
          code: "custom",
          path: [index, "placement"],
          message: "Multi-workspace assignments must place each workspace inline",
        });
      }
    });
  });

const taskLinksSchema = z
  .array(
    z.strictObject({
      taskKey: taskKeySchema,
      navLabel: z.string().trim().min(1),
      anchor: z.string().regex(/^[a-z][a-z0-9-]*$/),
    }),
  )
  .min(1);

export type TaskWorkspaceDefinition = z.output<typeof taskWorkspaceSchema>;

export const courseEntrySchema = z.discriminatedUnion("kind", [
  z.strictObject({
    kind: z.literal("course"),
    courseDefinitionKey: courseDefinitionKeySchema,
    draft: z.boolean().default(false),
    catalogOrder: z.number().int().nonnegative(),
    code: z.string(),
    navMark: z.string().regex(/^[A-Z0-9]{3}$/),
    tone: courseToneSchema,
    catalogUrl: externalUrlSchema.optional(),
    title: z.string(),
    summary: z.string(),
  }),
  z.strictObject({
    kind: z.literal("course-page"),
    page: z.string().regex(/^[a-z][a-z0-9]*(?:-[a-z0-9]+)*$/),
    hidden: z.boolean().default(false),
    order: z.number().int().nonnegative(),
    title: z.string(),
    navLabel: z.string().optional(),
    summary: z.string(),
  }),
  z.strictObject({
    kind: z.literal("week"),
    weekNumber: z.number().int().positive(),
    title: z.string(),
    summary: z.string(),
  }),
  z.strictObject({
    kind: z.literal("task"),
    ...orderedWeekContentFields,
    points: z.number().int().nonnegative(),
    files: z.array(taskFileSchema).default([]),
    workspaces: taskWorkspacesSchema.optional(),
    taskLinks: taskLinksSchema.optional(),
  }),
  z.strictObject({
    kind: z.literal("reading"),
    ...orderedWeekContentFields,
    files: z.array(taskFileSchema).default([]),
  }),
]);

export type CourseEntryData = z.output<typeof courseEntrySchema>;
