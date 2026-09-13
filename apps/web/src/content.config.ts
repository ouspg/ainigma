import { defineCollection } from "astro:content";
import { glob } from "astro/loaders";
import { courseEntrySchema } from "./lib/learning/course-frontmatter";

const courses = defineCollection({
  loader: glob({
    base: "../../courses",
    pattern: "**/*.{md,mdx}",
  }),
  schema: courseEntrySchema,
});

export const collections = { courses };
