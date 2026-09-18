import { z } from "astro/zod";

export const coursePageNames = ["announcements", "materials"] as const;
export const courseTones = ["blue", "orange", "teal"] as const;
export const courseStatuses = ["not-started", "in-progress", "completed"] as const;

export const coursePageNameSchema = z.enum(coursePageNames);
export const courseToneSchema = z.enum(courseTones);
export const courseStatusSchema = z.enum(courseStatuses);

export type CoursePageName = (typeof coursePageNames)[number];
export type CourseStatus = (typeof courseStatuses)[number];
export type CourseTone = (typeof courseTones)[number];
