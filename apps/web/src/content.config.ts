import { defineCollection } from "astro:content";
import { glob } from "astro/loaders";
import { canonicalCourseEntryId } from "./lib/learning/content-entry-id";
import { courseEntrySchema } from "./lib/learning/course-frontmatter";

const courses = defineCollection({
  loader: glob({
    base: "../../tracks",
    generateId: ({ entry }) => canonicalCourseEntryId(entry),
    // README files are operational notes, and task assets are declared
    // separately in task frontmatter rather than as content entries.
    pattern: ["**/*.{md,mdx}", "!**/README.md", "!**/assets/**"],
    retainBody: false,
  }),
  schema: courseEntrySchema,
});

export const collections = { courses };
