import { z } from "astro/zod";
import {
  isAssignmentKey,
  isCourseDefinitionKey,
  isCourseDefinitionReleaseId,
  isCourseDefinitionSlug,
  isCourseOfferingKey,
  parseCourseDefinitionKey,
  parseCourseDefinitionReleaseId,
  parseCourseDefinitionSlug,
  parseCourseOfferingKey,
  isSubpartKey,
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

export const assignmentKeySchema = z.string().refine(isAssignmentKey, "Invalid assignment key");

export const subpartKeySchema = z.string().refine(isSubpartKey, "Invalid assignment subpart key");
