// Builds committed course metadata and per-file previews from authored MDX frontmatter.
import {
  existsSync,
  readdirSync,
  readFileSync,
  realpathSync,
  rmdirSync,
  statSync,
  unlinkSync,
} from "node:fs";
import path from "node:path";
import { fileURLToPath, pathToFileURL } from "node:url";
import { z } from "astro/zod";
import { JSON_SCHEMA, load } from "js-yaml";
import { codeToHast, hastToHtml } from "shiki";
import { coursePageNameSchema, type CoursePageName } from "../src/lib/learning/course-grammar.ts";
import { courseEntrySchema, type CourseEntryData } from "../src/lib/learning/course-frontmatter.ts";
import { assignmentWorkspaceAnchor } from "../src/lib/assignment-workspace/anchors.ts";
import { canonicalCourseEntryId } from "../src/lib/learning/content-entry-id.ts";
import { courseAssetUrl, courseFilePreviewUrl } from "../src/lib/learning/course-asset-path.ts";
import { isCourseDefinitionSlug } from "../src/lib/learning/identifiers.ts";
import type { CourseFile } from "../src/lib/learning/course-files.ts";
import type { CourseDefinition } from "../src/lib/learning/types.ts";
import { writeGeneratedFile } from "./generated-file.ts";
import { normalizeShikiLanguage, shikiThemes } from "./syntax-highlighting.ts";

const root = fileURLToPath(new URL("../../../courses", import.meta.url));
const authoredAssetsDirectory = "assets";
const generatedDirectory = fileURLToPath(
  new URL("../src/lib/learning/generated/", import.meta.url),
);
const output = path.join(generatedDirectory, "course-manifest.ts");
const fileManifestOutput = path.join(generatedDirectory, "course-files.ts");
const filePreviewLoadersOutput = path.join(generatedDirectory, "course-file-previews.ts");
const filePreviewDirectory = path.join(generatedDirectory, "course-file-previews");
const previewLimitBytes = 128 * 1024;

// The browser assigns previews with innerHTML, where the endpoint's own CSP no
// longer applies, so the generator admits only Shiki's highlight structure.
const previewElementProperties: Readonly<Record<string, ReadonlySet<string>>> = {
  pre: new Set(["class", "style", "tabindex", "data-line-numbers"]),
  code: new Set(),
  span: new Set(["class", "style"]),
};

interface PreviewNode {
  readonly type: string;
  readonly tagName?: string;
  readonly properties?: Readonly<Record<string, unknown>>;
  readonly children?: readonly PreviewNode[];
}

function assertHighlightOnlyPreview(node: PreviewNode, source: string): void {
  if (node.type === "element") {
    const allowed = node.tagName === undefined ? undefined : previewElementProperties[node.tagName];
    const unexpected = Object.keys(node.properties ?? {}).find((name) => !allowed?.has(name));
    if (!allowed || unexpected !== undefined) {
      throw new Error(
        `Preview for ${source} contains <${node.tagName}${unexpected ? ` ${unexpected}` : ""}>`,
      );
    }
  } else if (node.type !== "root" && node.type !== "text") {
    throw new Error(`Preview for ${source} contains a ${node.type} node`);
  }
  node.children?.forEach((child) => assertHighlightOnlyPreview(child, source));
}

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
  readonly pages: Map<string, CourseEntryDataOfKind<"course-page">>;
  overview?: CourseEntryDataOfKind<"week">;
}

interface CourseGroup {
  readonly slug: string;
  readonly pages: Map<CoursePageName, CourseEntryDataOfKind<"course-page">>;
  readonly weeks: Map<string, WeekGroup>;
  overview?: CourseEntryDataOfKind<"course">;
}

interface GeneratedCourseFile extends Omit<CourseFile, "previewUrl"> {
  readonly preview?: GeneratedCourseFilePreview;
}

interface GeneratedCourseFilePreview {
  readonly html: string;
  readonly modulePath: string;
  readonly url: `/${string}`;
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
      // Course assets are declared by assignment frontmatter and are not
      // authored content entries. Auxiliary README files are likewise not
      // course pages and do not need entry frontmatter.
      if (entry.isDirectory() && entry.name === authoredAssetsDirectory) return [];
      if (entry.isFile() && entry.name === "README.md") return [];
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

  const group: WeekGroup = {
    slug,
    assignments: new Map(),
    readings: new Map(),
    pages: new Map(),
  };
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
        ...(assignment.workspaces || assignment.assignmentLinks
          ? {
              assignmentLinks: [
                ...(assignment.workspaces ?? []).map((workspace) => ({
                  assignmentKey: workspace.assignmentKey,
                  ...(workspace.navLabel ? { navLabel: workspace.navLabel } : {}),
                  anchor: assignmentWorkspaceAnchor(workspace.assignmentKey),
                })),
                ...(assignment.assignmentLinks ?? []),
              ],
            }
          : {}),
      }));
      const readings = inAuthoredOrder(week.readings).map(([slug, reading]) => ({
        slug,
        title: reading.navLabel ?? reading.title,
        summary: reading.summary,
        estimatedMinutes: reading.estimatedMinutes,
      }));
      const pages = inAuthoredOrder(week.pages).map(([slug, page]) => ({
        slug,
        title: page.navLabel ?? page.title,
      }));
      const navigation = [
        ...[...week.assignments].map(([slug, assignment]) => ({
          kind: "assignment" as const,
          slug,
          title: assignment.navLabel ?? assignment.title,
          order: assignment.order,
        })),
        ...[...week.pages].map(([slug, page]) => ({
          kind: "page" as const,
          slug,
          title: page.navLabel ?? page.title,
          order: page.order,
        })),
      ]
        .sort(
          (left, right) =>
            left.order - right.order ||
            compareText(left.slug, right.slug) ||
            compareText(left.kind, right.kind),
        )
        .map(({ order: _order, ...item }) => item);

      return {
        slug: week.slug,
        number: weekOverview.weekNumber,
        title: weekOverview.title,
        summary: weekOverview.summary,
        assignments,
        readings,
        pages,
        navigation,
      };
    })
    .sort((left, right) => left.number - right.number || compareText(left.slug, right.slug));

  const assignmentKeys = new Set<string>();
  for (const week of weeks) {
    for (const assignment of week.assignments) {
      for (const link of assignment.assignmentLinks ?? []) {
        if (assignmentKeys.has(link.assignmentKey)) {
          throw new Error(`Duplicate assignment key ${link.assignmentKey} in course ${group.slug}`);
        }
        assignmentKeys.add(link.assignmentKey);
      }
    }
  }

  const pages = [...group.pages.entries()]
    .sort(
      ([leftName, left], [rightName, right]) =>
        left.order - right.order || compareText(leftName, rightName),
    )
    .map(([pageName, page]) => ({
      page: pageName,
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

interface ResolvedCourseAsset {
  readonly absolutePath: string;
  /** Validated course/week/asset path used by the streaming endpoint. */
  readonly assetRelativePath: string;
  /** Authored path relative to the configured courses root. */
  readonly sourcePath: string;
}

function resolvedCourseAsset(relativePath: string, sourcePath: string): ResolvedCourseAsset {
  const sourceParts = sourcePath.split("/");
  const courseSlug = sourceParts[0];
  const weekSlug = sourceParts[1];
  // Entries live directly in their week directory or under its readings/ folder.
  const isWeekEntry = sourceParts.length === 3;
  const isReadingEntry = sourceParts.length === 4 && sourceParts[2] === "readings";
  if (
    (!isWeekEntry && !isReadingEntry) ||
    !courseSlug ||
    !weekSlug ||
    !isCourseDefinitionSlug(courseSlug)
  ) {
    throw new Error(
      `Assignment file ${relativePath} has an invalid source location: ${sourcePath}`,
    );
  }

  const authoredAssetsPrefix = `${authoredAssetsDirectory}/`;
  if (!relativePath.startsWith(authoredAssetsPrefix)) {
    throw new Error(
      `Assignment file ${relativePath} in ${sourcePath} must be under that week's assets/ directory`,
    );
  }

  const assetRelativePath = relativePath.slice(authoredAssetsPrefix.length);
  const normalizedAssetRelativePath = path.posix.normalize(assetRelativePath);
  if (
    assetRelativePath === "" ||
    normalizedAssetRelativePath !== assetRelativePath ||
    normalizedAssetRelativePath === "." ||
    normalizedAssetRelativePath.startsWith("../") ||
    path.posix.isAbsolute(normalizedAssetRelativePath)
  ) {
    throw new Error(`Assignment file path is not a normalized asset path: ${relativePath}`);
  }

  const assetsRoot = path.resolve(root, courseSlug, weekSlug, "assets");
  const absolutePath = path.resolve(assetsRoot, ...assetRelativePath.split("/"));
  const relativeToAssetsRoot = path.relative(assetsRoot, absolutePath);
  if (
    relativeToAssetsRoot === "" ||
    relativeToAssetsRoot.startsWith("..") ||
    path.isAbsolute(relativeToAssetsRoot)
  ) {
    throw new Error(`Assignment file escapes the week's assets directory: ${relativePath}`);
  }

  const resolvedAssetRelativePath = path.posix.join(courseSlug, weekSlug, assetRelativePath);
  const authoredSourcePath = path.posix.join(
    courseSlug,
    weekSlug,
    authoredAssetsDirectory,
    assetRelativePath,
  );

  // Do not let a repository symlink make a preview or streamed download point
  // outside the explicitly allowed week's asset tree.
  let resolvedRoot: string;
  try {
    resolvedRoot = realpathSync(assetsRoot);
  } catch {
    return {
      absolutePath,
      assetRelativePath: resolvedAssetRelativePath,
      sourcePath: authoredSourcePath,
    };
  }

  let resolvedFile: string;
  try {
    resolvedFile = realpathSync(absolutePath);
  } catch {
    return {
      absolutePath,
      assetRelativePath: resolvedAssetRelativePath,
      sourcePath: authoredSourcePath,
    };
  }

  const resolvedRelativePath = path.relative(resolvedRoot, resolvedFile);
  if (
    resolvedRelativePath === "" ||
    resolvedRelativePath.startsWith("..") ||
    path.isAbsolute(resolvedRelativePath)
  ) {
    throw new Error(`Assignment file symlink escapes the week's assets directory: ${relativePath}`);
  }

  return {
    absolutePath: resolvedFile,
    assetRelativePath: resolvedAssetRelativePath,
    sourcePath: authoredSourcePath,
  };
}

function courseAssetSize(asset: ResolvedCourseAsset, relativePath: string): number {
  let stats;
  try {
    stats = statSync(asset.absolutePath);
  } catch {
    throw new Error(`Assignment file does not exist: ${relativePath}`);
  }
  if (!stats.isFile()) {
    throw new Error(`Assignment file is not a regular file: ${relativePath}`);
  }
  return stats.size;
}

export async function buildCourseFileManifest(
  records: readonly AuthoredCourseRecord[],
): Promise<Readonly<Record<string, readonly GeneratedCourseFile[]>>> {
  const filesByEntryId: Record<string, readonly GeneratedCourseFile[]> = {};
  const sourceByAssetUrl = new Map<
    string,
    {
      readonly sourcePath: string;
      readonly entryIds: Set<string>;
      previewLanguage?: string;
      previewHtml?: string;
    }
  >();

  const orderedRecords = [...records].sort((left, right) =>
    compareText(canonicalCourseEntryId(left.sourcePath), canonicalCourseEntryId(right.sourcePath)),
  );
  for (const record of orderedRecords) {
    if (record.data.kind !== "assignment" && record.data.kind !== "reading") continue;
    if (record.data.files.length === 0) continue;

    const ids = new Set<string>();
    const files: GeneratedCourseFile[] = [];
    for (const file of record.data.files) {
      if (ids.has(file.id)) {
        throw new Error(`Duplicate assignment file ID ${file.id} in ${record.sourcePath}`);
      }
      ids.add(file.id);

      const asset = resolvedCourseAsset(file.path, record.sourcePath);
      const sizeBytes = courseAssetSize(asset, `${file.path} (${record.sourcePath})`);
      const url = courseAssetUrl(asset.assetRelativePath);
      if (file.preview && sizeBytes > previewLimitBytes) {
        throw new Error(
          `Preview file ${file.path} exceeds ${previewLimitBytes} bytes; set preview: false`,
        );
      }
      const entryId = canonicalCourseEntryId(record.sourcePath);
      let registration = sourceByAssetUrl.get(url);
      if (registration !== undefined) {
        if (registration.sourcePath !== asset.sourcePath) {
          throw new Error(
            `Assignment files collide at ${url}: ${registration.sourcePath}, ${asset.sourcePath}`,
          );
        }
      } else {
        registration = {
          sourcePath: asset.sourcePath,
          entryIds: new Set(),
        };
        sourceByAssetUrl.set(url, registration);
      }
      if (registration.entryIds.has(entryId)) {
        throw new Error(`Assignment file ${url} is listed more than once in ${record.sourcePath}`);
      }
      registration.entryIds.add(entryId);

      // Shiki escapes source text before adding its own spans, and the tree is
      // checked before serialization. Keep this as the only producer of
      // previewHtml; the preview endpoint returns only this generated markup,
      // never file contents or request data directly.
      if (file.preview) {
        if (file.language === undefined) {
          throw new Error(`Preview file ${file.path} must declare a language`);
        }
        if (
          registration.previewLanguage !== undefined &&
          registration.previewLanguage !== file.language
        ) {
          throw new Error(`Assignments declare conflicting preview languages for ${url}`);
        }
        registration.previewLanguage = file.language;
        if (registration.previewHtml === undefined) {
          const bytes = readFileSync(asset.absolutePath);
          if (bytes.byteLength > previewLimitBytes) {
            throw new Error(
              `Preview file ${file.path} exceeds ${previewLimitBytes} bytes; set preview: false`,
            );
          }
          if (bytes.includes(0)) {
            throw new Error(`Preview file ${file.path} is binary; set preview: false`);
          }
          const preview = await codeToHast(bytes.toString("utf8"), {
            lang: normalizeShikiLanguage(file.language),
            themes: shikiThemes,
            defaultColor: false,
            meta: { "data-line-numbers": "on" },
          });
          assertHighlightOnlyPreview(preview, file.path);
          registration.previewHtml = hastToHtml(preview);
        }
      }
      const generatedFile = {
        id: file.id,
        name: file.label ?? path.posix.basename(file.path),
        url: url as `/${string}`,
        sourcePath: asset.sourcePath,
        language: file.language ?? "Binary",
        sizeBytes,
        ...(file.preview && registration.previewHtml !== undefined
          ? {
              preview: {
                html: registration.previewHtml,
                modulePath: `${asset.assetRelativePath}.ts`,
                url: courseFilePreviewUrl(asset.assetRelativePath),
              },
            }
          : {}),
      } satisfies GeneratedCourseFile;
      files.push(generatedFile);
    }

    filesByEntryId[canonicalCourseEntryId(record.sourcePath)] = files;
  }

  return filesByEntryId;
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
        if (sourceParts.length === 3 && sourceParts[1]) {
          const filePage = markdownStem(sourceParts[2] ?? "");
          if (filePage !== data.page) {
            throw new Error(
              `Week page filename ${filePage} disagrees with page field ${data.page}`,
            );
          }
          const week = getWeekGroup(group, sourceParts[1]);
          if (!data.hidden) week.pages.set(data.page, data);
          break;
        }
        if (sourceParts.length !== 2) invalidStructure(record, `${courseSlug}/<page>.mdx`);
        const filePage = markdownStem(sourceParts[1] ?? "");
        if (filePage !== data.page) {
          throw new Error(
            `Course page filename ${filePage} disagrees with page field ${data.page}`,
          );
        }
        const pageName = coursePageNameSchema.safeParse(data.page);
        if (!pageName.success) {
          throw new Error(`Unsupported root course page ${data.page}`);
        }
        if (!data.hidden) group.pages.set(pageName.data, data);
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

function allGeneratedFiles(
  files: Readonly<Record<string, readonly GeneratedCourseFile[]>>,
): GeneratedCourseFile[] {
  return Object.entries(files)
    .sort(([left], [right]) => compareText(left, right))
    .flatMap(([, entryFiles]) => entryFiles);
}

function generatedFileMetadata(file: GeneratedCourseFile) {
  const { preview, ...metadata } = file;
  return {
    ...metadata,
    ...(preview ? { previewUrl: preview.url } : {}),
  };
}

function renderManifest(definitions: readonly CourseDefinition[]): string {
  return `// @generated by scripts/build-course-manifest.ts — do not edit manually.\nimport type { CourseDefinition } from "../types";\n\nexport const COURSE_DEFINITIONS = ${JSON.stringify(definitions, null, 2)} as const satisfies readonly CourseDefinition[];\n`;
}

function renderFileManifest(
  files: Readonly<Record<string, readonly GeneratedCourseFile[]>>,
): string {
  const metadata = Object.fromEntries(
    Object.entries(files).map(([entryId, entryFiles]) => [
      entryId,
      entryFiles.map(generatedFileMetadata),
    ]),
  );
  return `// @generated by scripts/build-course-manifest.ts — do not edit manually.\nimport type { CourseFile } from "../course-files";\n\nexport const COURSE_ASSIGNMENT_FILES: Readonly<Record<string, readonly CourseFile[]>> = ${JSON.stringify(metadata, null, 2)};\n`;
}

function renderFilePreview(previewHtml: string): string {
  return `// @generated by scripts/build-course-manifest.ts — do not edit manually.\nconst COURSE_FILE_PREVIEW = ${JSON.stringify(previewHtml)};\n\nexport default COURSE_FILE_PREVIEW;\n`;
}

function generatedFilePreviews(
  files: Readonly<Record<string, readonly GeneratedCourseFile[]>>,
): GeneratedCourseFilePreview[] {
  const previewsByUrl = new Map<string, GeneratedCourseFilePreview>();
  for (const file of allGeneratedFiles(files)) {
    if (file.preview) previewsByUrl.set(file.preview.url, file.preview);
  }
  return [...previewsByUrl.values()].sort((left, right) => compareText(left.url, right.url));
}

function renderFilePreviewLoaders(previews: readonly GeneratedCourseFilePreview[]): string {
  const entries = previews
    .map(
      (preview) =>
        `  ${JSON.stringify(preview.url)}: () => import(${JSON.stringify(`./course-file-previews/${preview.modulePath}`)}).then((module) => module.default),`,
    )
    .join("\n");
  return `// @generated by scripts/build-course-manifest.ts — do not edit manually.\nexport const COURSE_FILE_PREVIEW_LOADERS: Readonly<Record<string, () => Promise<string>>> = {\n${entries}\n};\n`;
}

function renderFilePreviewSources(
  previews: readonly GeneratedCourseFilePreview[],
): ReadonlyMap<string, string> {
  return new Map(previews.map((preview) => [preview.modulePath, renderFilePreview(preview.html)]));
}

function generatedFilesIn(directory: string, rootDirectory = directory): string[] {
  if (!existsSync(directory)) return [];
  return readdirSync(directory, { withFileTypes: true }).flatMap((entry) => {
    const fullPath = path.join(directory, entry.name);
    if (entry.isDirectory()) return generatedFilesIn(fullPath, rootDirectory);
    return entry.isFile() ? [path.relative(rootDirectory, fullPath).split(path.sep).join("/")] : [];
  });
}

function generatedFilesAreCurrent(
  directory: string,
  expected: ReadonlyMap<string, string>,
): boolean {
  const actualPaths = generatedFilesIn(directory).sort(compareText);
  const expectedPaths = [...expected.keys()].sort(compareText);
  return (
    JSON.stringify(actualPaths) === JSON.stringify(expectedPaths) &&
    actualPaths.every((relativePath) => {
      const expectedSource = expected.get(relativePath);
      return (
        expectedSource !== undefined &&
        readFileSync(path.join(directory, ...relativePath.split("/")), "utf8") === expectedSource
      );
    })
  );
}

function removeStaleGeneratedFiles(directory: string, expectedPaths: ReadonlySet<string>): void {
  if (!existsSync(directory)) return;
  for (const entry of readdirSync(directory, { withFileTypes: true })) {
    const fullPath = path.join(directory, entry.name);
    if (entry.isDirectory()) {
      removeStaleGeneratedFiles(fullPath, expectedPaths);
      if (readdirSync(fullPath).length === 0) rmdirSync(fullPath);
      continue;
    }
    const relativePath = path.relative(filePreviewDirectory, fullPath).split(path.sep).join("/");
    if (entry.isFile() && !expectedPaths.has(relativePath)) unlinkSync(fullPath);
  }
}

function writeGeneratedPreviewFiles(sources: ReadonlyMap<string, string>): void {
  removeStaleGeneratedFiles(filePreviewDirectory, new Set(sources.keys()));
  for (const [relativePath, source] of sources) {
    writeGeneratedFile(path.join(filePreviewDirectory, ...relativePath.split("/")), source);
  }
}

async function main(): Promise<void> {
  const arguments_ = process.argv.slice(2);
  if (arguments_.length > 1 || (arguments_.length === 1 && arguments_[0] !== "--check")) {
    throw new Error("Usage: node scripts/build-course-manifest.ts [--check]");
  }

  const records = readCourseRecords();
  const source = renderManifest(buildCourseDefinitions(records));
  const files = await buildCourseFileManifest(records);
  const fileSource = renderFileManifest(files);
  const previews = generatedFilePreviews(files);
  const filePreviewLoadersSource = renderFilePreviewLoaders(previews);
  const filePreviewSources = renderFilePreviewSources(previews);
  if (arguments_[0] === "--check") {
    if (
      !existsSync(output) ||
      readFileSync(output, "utf8") !== source ||
      !existsSync(fileManifestOutput) ||
      readFileSync(fileManifestOutput, "utf8") !== fileSource ||
      !existsSync(filePreviewLoadersOutput) ||
      readFileSync(filePreviewLoadersOutput, "utf8") !== filePreviewLoadersSource ||
      !generatedFilesAreCurrent(filePreviewDirectory, filePreviewSources)
    ) {
      throw new Error("Course manifest is stale; run `vp run course:generate`");
    }
    console.log(`checked ${output} (${source.length} bytes)`);
    console.log(`checked ${fileManifestOutput} (${fileSource.length} bytes)`);
    console.log(`checked ${filePreviewLoadersOutput} (${filePreviewLoadersSource.length} bytes)`);
    console.log(`checked ${filePreviewDirectory} (${filePreviewSources.size} files)`);
    return;
  }

  const changed = writeGeneratedFile(output, source);
  console.log(`${changed ? "wrote" : "unchanged"} ${output} (${source.length} bytes)`);
  const filesChanged = writeGeneratedFile(fileManifestOutput, fileSource);
  console.log(
    `${filesChanged ? "wrote" : "unchanged"} ${fileManifestOutput} (${fileSource.length} bytes)`,
  );
  const loadersChanged = writeGeneratedFile(filePreviewLoadersOutput, filePreviewLoadersSource);
  console.log(
    `${loadersChanged ? "wrote" : "unchanged"} ${filePreviewLoadersOutput} (${filePreviewLoadersSource.length} bytes)`,
  );
  writeGeneratedPreviewFiles(filePreviewSources);
  console.log(`synced ${filePreviewDirectory} (${filePreviewSources.size} files)`);
}

const invokedScript = process.argv[1];
if (invokedScript && import.meta.url === pathToFileURL(path.resolve(invokedScript)).href) {
  void main().catch((error: unknown) => {
    console.error(error instanceof Error ? error.message : error);
    process.exitCode = 1;
  });
}
