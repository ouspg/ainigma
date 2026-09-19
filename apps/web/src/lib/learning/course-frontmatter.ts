import { z } from "astro/zod";
import type { ExternalUrl } from "../external-links";
import { coursePageNameSchema, courseToneSchema } from "./course-grammar.ts";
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
    page: coursePageNameSchema,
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
    kind: z.literal("assignment"),
    ...orderedWeekContentFields,
    points: z.number().int().nonnegative(),
  }),
  z.strictObject({
    kind: z.literal("reading"),
    ...orderedWeekContentFields,
  }),
]);

export type CourseEntryData = z.output<typeof courseEntrySchema>;
