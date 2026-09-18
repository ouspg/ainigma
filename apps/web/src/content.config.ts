import { defineCollection } from "astro:content";
import { glob } from "astro/loaders";
import { canonicalCourseEntryId } from "./lib/learning/content-entry-id";
import { courseEntrySchema } from "./lib/learning/course-frontmatter";

const courses = defineCollection({
  loader: glob({
    base: "../../courses",
    generateId: ({ entry }) => canonicalCourseEntryId(entry),
    pattern: "**/*.{md,mdx}",
    retainBody: false,
  }),
  schema: courseEntrySchema,
});

export const collections = { courses };
