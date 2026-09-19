import { render, type RenderResult } from "astro:content";
import type { CourseRouteContext } from "../middleware/request-state";
import type { CoursePageData, OutlineSection } from "./catalog";
import { buildOutlineSections } from "./catalog";
import { getPublishedCourseEntry } from "./content-entry";
import { getCourseAssignmentFiles, type CourseFile } from "./course-files";
import type { CourseEntry, CourseEntryKind } from "./course-manifest";
import { loadCoursePageData } from "./page-data";
import type { CourseInfo } from "./types";

type CourseEntryOfKind<Kind extends CourseEntryKind> = Omit<CourseEntry, "data"> & {
  data: Extract<CourseEntry["data"], { kind: Kind }>;
};

function isCourseEntryOfKind<Kind extends CourseEntryKind>(
  entry: CourseEntry,
  kind: Kind,
): entry is CourseEntryOfKind<Kind> {
  return entry.data.kind === kind;
}

export interface CourseContentPageData<Kind extends CourseEntryKind> {
  page: CoursePageData;
  entry: CourseEntryOfKind<Kind>;
  Content: RenderResult["Content"];
  files: readonly CourseFile[];
  outline: OutlineSection[];
}

/** Load an authorized course page together with its published MDX content. */
export async function loadCourseContentPageData<Kind extends CourseEntryKind>(
  context: CourseRouteContext,
  getEntryId: (course: CourseInfo) => string,
  kind: Kind,
): Promise<CourseContentPageData<Kind> | null> {
  const page = await loadCoursePageData(context);

  const entry = await getPublishedCourseEntry(getEntryId(page.course));
  if (!entry || !isCourseEntryOfKind(entry, kind)) return null;

  const { Content, headings, remarkPluginFrontmatter } = await render(entry);
  return {
    page,
    entry,
    Content,
    files: entry.data.kind === "assignment" ? getCourseAssignmentFiles(entry.id) : [],
    outline: buildOutlineSections(headings, remarkPluginFrontmatter.activityOutline),
  };
}
