export const coursePageNames = ["announcements", "materials"] as const;
export const courseTones = ["blue", "orange", "teal"] as const;
export const courseStatuses = ["not-started", "in-progress", "completed"] as const;

export type CoursePageName = (typeof coursePageNames)[number];
export type CourseStatus = (typeof courseStatuses)[number];
export type CourseTone = (typeof courseTones)[number];
