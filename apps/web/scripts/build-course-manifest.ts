// Builds the committed course manifest from the authored MDX frontmatter.
import { existsSync, readdirSync, readFileSync } from "node:fs";
import path from "node:path";
import { fileURLToPath, pathToFileURL } from "node:url";
import { z } from "astro/zod";
import { JSON_SCHEMA, load } from "js-yaml";
import { courseEntrySchema, type CourseEntryData } from "../src/lib/learning/course-frontmatter.ts";
import { canonicalCourseEntryId } from "../src/lib/learning/content-entry-id.ts";
import { isCourseDefinitionSlug } from "../src/lib/learning/identifiers.ts";
import type { CourseDefinition } from "../src/lib/learning/types.ts";
import { writeGeneratedFile } from "./generated-file.ts";

const root = fileURLToPath(new URL("../../../courses", import.meta.url));
const output = fileURLToPath(
  new URL("../src/lib/learning/course-manifest.generated.ts", import.meta.url),
);

type CourseEntryKind = CourseEntryData["kind"];
type CourseEntryDataOfKind<Kind extends CourseEntryKind> = Extract<CourseEntryData, { kind: Kind }>;

export interface AuthoredCourseRecord {
  readonly sourcePath: string;
  readonly data: CourseEntryData;
}

interface WeekGroup {
  readonly slug: string;
  readonly assignments: Map<string, CourseEntryDataOfKind<"assignment">>;
  readonly readings: Map<string, CourseEntryDataOfKind<"reading">>;
  overview?: CourseEntryDataOfKind<"week">;
}

interface CourseGroup {
  readonly slug: string;
  readonly pages: Map<string, CourseEntryDataOfKind<"course-page">>;
  readonly weeks: Map<string, WeekGroup>;
  overview?: CourseEntryDataOfKind<"course">;
}

function compareText(left: string, right: string): number {
  return left < right ? -1 : left > right ? 1 : 0;
}

function inAuthoredOrder<Value extends { readonly order: number }>(
  entries: ReadonlyMap<string, Value>,
): [string, Value][] {
  return [...entries.entries()].sort(
    ([leftSlug, left], [rightSlug, right]) =>
      left.order - right.order || compareText(leftSlug, rightSlug),
  );
}

function filesIn(directory: string): string[] {
  return readdirSync(directory, { withFileTypes: true })
    .flatMap((entry) => {
      const fullPath = path.join(directory, entry.name);
      return entry.isDirectory()
        ? filesIn(fullPath)
        : /\.(md|mdx)$/.test(entry.name)
          ? [fullPath]
          : [];
    })
    .sort(compareText);
}

function readFrontmatter(file: string): unknown {
  const source = readFileSync(file, "utf8");
  const match = source.match(/^---\s*\n([\s\S]*?)\n---(?:\s|$)/);
  const yaml = match?.[1];
  if (yaml === undefined) throw new Error(`Missing frontmatter: ${path.relative(root, file)}`);
  return load(yaml, { schema: JSON_SCHEMA });
}

function markdownStem(fileName: string): string {
  const stem = fileName.match(/^(.+)\.(?:md|mdx)$/)?.[1];
  if (stem === undefined) throw new Error(`Course source is not Markdown: ${fileName}`);
  return stem;
}

function getCourseGroup(groups: Map<string, CourseGroup>, slug: string): CourseGroup {
  const existing = groups.get(slug);
  if (existing) return existing;

  const group: CourseGroup = {
    slug,
    pages: new Map(),
    weeks: new Map(),
  };
  groups.set(slug, group);
  return group;
}

function getWeekGroup(course: CourseGroup, slug: string): WeekGroup {
  const existing = course.weeks.get(slug);
  if (existing) return existing;

  const group: WeekGroup = { slug, assignments: new Map(), readings: new Map() };
  course.weeks.set(slug, group);
  return group;
}

function invalidStructure(record: AuthoredCourseRecord, expected: string): never {
  throw new Error(
    `Invalid ${record.data.kind} location ${record.sourcePath}; expected ${expected}`,
  );
}

function buildDefinition(group: CourseGroup): CourseDefinition {
  const overview = group.overview;
  if (!overview) {
    throw new Error(`Course folder ${group.slug} must contain exactly one root overview`);
  }

  const weekNumbers = new Set<number>();
  const weeks = [...group.weeks.values()]
    .map((week) => {
      const weekOverview = week.overview;
      if (!weekOverview) {
        throw new Error(`Content in ${group.slug}/${week.slug} has no containing week`);
      }
      if (weekNumbers.has(weekOverview.weekNumber)) {
        throw new Error(`Duplicate week number ${weekOverview.weekNumber} in course ${group.slug}`);
      }
      weekNumbers.add(weekOverview.weekNumber);

      const assignments = inAuthoredOrder(week.assignments).map(([slug, assignment]) => ({
        slug,
        title: assignment.navLabel ?? assignment.title,
        summary: assignment.summary,
        estimatedMinutes: assignment.estimatedMinutes,
        points: assignment.points,
      }));
      const readings = inAuthoredOrder(week.readings).map(([slug, reading]) => ({
        slug,
        title: reading.navLabel ?? reading.title,
        summary: reading.summary,
        estimatedMinutes: reading.estimatedMinutes,
      }));

      return {
        slug: week.slug,
        number: weekOverview.weekNumber,
        title: weekOverview.title,
        summary: weekOverview.summary,
        assignments,
        readings,
      };
    })
    .sort((left, right) => left.number - right.number || compareText(left.slug, right.slug));

  const pages = [...group.pages.values()]
    .sort((left, right) => left.order - right.order || compareText(left.page, right.page))
    .map((page) => ({
      page: page.page,
      title: page.title,
      label: page.navLabel ?? page.title,
    }));

  return {
    courseDefinitionSlug: group.slug,
    courseDefinitionKey: overview.courseDefinitionKey,
    code: overview.code,
    navMark: overview.navMark,
    title: overview.title,
    summary: overview.summary,
    catalogUrl: overview.catalogUrl ?? null,
    catalogOrder: overview.catalogOrder,
    tone: overview.tone,
    draft: overview.draft,
    weeks,
    pages,
    assignmentCount: weeks.reduce((count, week) => count + week.assignments.length, 0),
  };
}

/** Build and validate the complete manifest independently of filesystem order. */
export function buildCourseDefinitions(
  records: readonly AuthoredCourseRecord[],
): readonly CourseDefinition[] {
  if (records.length === 0) throw new Error("No course content files found");

  const groups = new Map<string, CourseGroup>();
  const sourceByEntryId = new Map<string, string>();
  const slugByDefinitionKey = new Map<string, string>();

  for (const record of records) {
    const entryId = canonicalCourseEntryId(record.sourcePath);
    const existingSource = sourceByEntryId.get(entryId);
    if (existingSource) {
      throw new Error(
        `Duplicate canonical course entry ID ${entryId}: ${existingSource}, ${record.sourcePath}`,
      );
    }
    sourceByEntryId.set(entryId, record.sourcePath);

    const sourceParts = record.sourcePath.split("/");
    const courseSlug = sourceParts[0];
    if (!courseSlug || !isCourseDefinitionSlug(courseSlug)) {
      throw new Error(`Invalid course definition slug in ${record.sourcePath}`);
    }
    const group = getCourseGroup(groups, courseSlug);
    const data = record.data;

    switch (data.kind) {
      case "course": {
        if (sourceParts.length !== 2 || markdownStem(sourceParts[1] ?? "") !== "index") {
          invalidStructure(record, `${courseSlug}/index.mdx`);
        }
        if (group.overview) {
          throw new Error(`Course folder ${courseSlug} has more than one root overview`);
        }
        const existingSlug = slugByDefinitionKey.get(data.courseDefinitionKey);
        if (existingSlug) {
          throw new Error(
            `Duplicate course definition key ${data.courseDefinitionKey}: ${existingSlug}, ${courseSlug}`,
          );
        }
        slugByDefinitionKey.set(data.courseDefinitionKey, courseSlug);
        group.overview = data;
        break;
      }
      case "course-page": {
        if (sourceParts.length !== 2) invalidStructure(record, `${courseSlug}/${data.page}.mdx`);
        const filePage = markdownStem(sourceParts[1] ?? "");
        if (filePage !== data.page) {
          throw new Error(
            `Course page filename ${filePage} disagrees with page field ${data.page}`,
          );
        }
        group.pages.set(data.page, data);
        break;
      }
      case "week": {
        if (
          sourceParts.length !== 3 ||
          markdownStem(sourceParts[2] ?? "") !== "index" ||
          !sourceParts[1]
        ) {
          invalidStructure(record, `${courseSlug}/<week>/index.mdx`);
        }
        const week = getWeekGroup(group, sourceParts[1]);
        week.overview = data;
        break;
      }
      case "assignment": {
        if (sourceParts.length !== 3 || !sourceParts[1]) {
          invalidStructure(record, `${courseSlug}/<week>/<assignment>.mdx`);
        }
        const assignmentSlug = markdownStem(sourceParts[2] ?? "");
        if (assignmentSlug === "index") {
          invalidStructure(record, `${courseSlug}/<week>/<assignment>.mdx`);
        }
        const week = getWeekGroup(group, sourceParts[1]);
        week.assignments.set(assignmentSlug, data);
        break;
      }
      case "reading": {
        if (sourceParts.length !== 4 || sourceParts[2] !== "readings" || !sourceParts[1]) {
          invalidStructure(record, `${courseSlug}/<week>/readings/<reading>.mdx`);
        }
        const readingSlug = markdownStem(sourceParts[3] ?? "");
        if (readingSlug === "index") {
          invalidStructure(record, `${courseSlug}/<week>/readings/<reading>.mdx`);
        }
        const week = getWeekGroup(group, sourceParts[1]);
        week.readings.set(readingSlug, data);
        break;
      }
    }
  }

  return [...groups.values()]
    .map(buildDefinition)
    .sort(
      (left, right) =>
        left.catalogOrder - right.catalogOrder ||
        compareText(left.courseDefinitionKey, right.courseDefinitionKey) ||
        compareText(left.courseDefinitionSlug, right.courseDefinitionSlug),
    );
}

function readCourseRecords(): AuthoredCourseRecord[] {
  return filesIn(root).map((file) => {
    const sourcePath = path.relative(root, file).split(path.sep).join("/");
    const id = canonicalCourseEntryId(sourcePath);
    const result = courseEntrySchema.safeParse(readFrontmatter(file));
    if (!result.success) {
      throw new Error(`Invalid course frontmatter in ${id}:\n${z.prettifyError(result.error)}`);
    }
    return { sourcePath, data: result.data };
  });
}

function renderManifest(definitions: readonly CourseDefinition[]): string {
  return `// @generated by scripts/build-course-manifest.ts — do not edit manually.\nimport type { CourseDefinition } from "./types";\n\nexport const COURSE_DEFINITIONS = ${JSON.stringify(definitions, null, 2)} as const satisfies readonly CourseDefinition[];\n`;
}

function main(): void {
  const arguments_ = process.argv.slice(2);
  if (arguments_.length > 1 || (arguments_.length === 1 && arguments_[0] !== "--check")) {
    throw new Error("Usage: node scripts/build-course-manifest.ts [--check]");
  }

  const source = renderManifest(buildCourseDefinitions(readCourseRecords()));
  if (arguments_[0] === "--check") {
    if (!existsSync(output) || readFileSync(output, "utf8") !== source) {
      throw new Error("Course manifest is stale; run `vp run course:generate`");
    }
    console.log(`checked ${output} (${source.length} bytes)`);
    return;
  }

  const changed = writeGeneratedFile(output, source);
  console.log(`${changed ? "wrote" : "unchanged"} ${output} (${source.length} bytes)`);
}

const invokedScript = process.argv[1];
if (invokedScript && import.meta.url === pathToFileURL(path.resolve(invokedScript)).href) main();
