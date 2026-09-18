import { z } from "astro/zod";
import type { ExternalUrl } from "../external-links";
import { coursePageNames, courseStatuses, courseTones } from "./course-grammar.ts";
import { courseDefinitionKeySchema } from "./identifier-schemas.ts";

const externalUrlSchema = z
  .url()
  .refine((value) => value.startsWith("https://"), "External URLs must use HTTPS")
  .transform((value): ExternalUrl => value as ExternalUrl);

export const coursePageNameSchema = z.enum(coursePageNames);
export const courseToneSchema = z.enum(courseTones);
export const courseStatusSchema = z.enum(courseStatuses);

export const courseEntrySchema = z.discriminatedUnion("kind", [
  z.object({
    kind: z.literal("course"),
    courseDefinitionKey: courseDefinitionKeySchema,
    draft: z.boolean().default(false),
    order: z.number().int().nonnegative(),
    catalogOrder: z.number().int().nonnegative(),
    code: z.string(),
    navMark: z.string().regex(/^[A-Z0-9]{3}$/),
    tone: courseToneSchema,
    catalogUrl: externalUrlSchema.optional(),
    title: z.string(),
    navLabel: z.string().optional(),
    summary: z.string(),
    status: courseStatusSchema.optional(),
    showProgress: z.boolean().default(true),
  }),
  z.object({
    kind: z.literal("course-page"),
    page: coursePageNameSchema,
    order: z.number().int().nonnegative(),
    title: z.string(),
    navLabel: z.string().optional(),
    summary: z.string(),
    showProgress: z.boolean().default(true),
  }),
  z.object({
    kind: z.literal("week"),
    order: z.number().int().nonnegative(),
    weekNumber: z.number().int().positive(),
    title: z.string(),
    navLabel: z.string().optional(),
    summary: z.string(),
  }),
  z.object({
    kind: z.literal("assignment"),
    order: z.number().int().nonnegative(),
    title: z.string(),
    navLabel: z.string().optional(),
    summary: z.string(),
    estimatedMinutes: z.number().int().nonnegative(),
    points: z.number().int().nonnegative(),
    showProgress: z.boolean().default(true),
  }),
]);
