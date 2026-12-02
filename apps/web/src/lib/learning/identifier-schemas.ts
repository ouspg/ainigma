import { z } from "astro/zod";
import {
  isTaskKey,
  isCourseDefinitionKey,
  isCourseDefinitionReleaseId,
  isCourseDefinitionSlug,
  isCourseOfferingKey,
  parseCourseDefinitionKey,
  parseCourseDefinitionReleaseId,
  parseCourseDefinitionSlug,
  parseCourseOfferingKey,
  isStageKey,
} from "./identifiers.ts";

export const courseOfferingKeySchema = z
  .string()
  .refine(isCourseOfferingKey, "Invalid course offering key")
  .transform(parseCourseOfferingKey);

export const courseDefinitionKeySchema = z
  .string()
  .refine(isCourseDefinitionKey, "Invalid course definition key")
  .transform(parseCourseDefinitionKey);

export const courseDefinitionSlugSchema = z
  .string()
  .refine(isCourseDefinitionSlug, "Invalid course definition slug")
  .transform(parseCourseDefinitionSlug);

export const courseDefinitionReleaseIdSchema = z
  .string()
  .refine(isCourseDefinitionReleaseId, "Invalid course definition release ID")
  .transform(parseCourseDefinitionReleaseId);

export const taskKeySchema = z.string().refine(isTaskKey, "Invalid assignment key");

export const stageKeySchema = z.string().refine(isStageKey, "Invalid assignment subpart key");
