import { getLocale, getMessages, type Locale } from "../i18n";
import type { CourseRouteContext } from "../middleware/request-state";
import {
  courseRouteTargetPath,
  parseCourseWeekContentSubpath,
  type AppPath,
  type CoursePageName,
} from "../routes";
import { assignmentPageDeadline, type AssignmentPageDeadline } from "./assignment-page-deadline";
import { loadCourseContentPageData, type CourseContentPageData } from "./course-content";
import type { CourseFile } from "./course-files";
import type { AssignmentWorkspaceDefinition } from "./course-frontmatter";
import type { CourseEntryKind } from "./course-manifest";
import type { CourseInfo, WeekInfo } from "./types";
import { buildCourseRouteKey } from "./identifiers";

export interface ReadingPageLink {
  href: AppPath;
  label: string;
}

export type ReadingHeaderMeta =
  | {
      variant: "inline";
      items: readonly {
        text: string;
        icon?: "duration";
      }[];
    }
  | {
      variant: "stats";
      items: readonly {
        kind: "duration" | "points";
        value: number;
        label: string;
      }[];
    };

export interface CourseReadingPageViewProps {
  currentPath: AppPath;
  deadline?: AssignmentPageDeadline;
  files: readonly CourseFile[];
  eyebrow: string;
  locale: Locale;
  meta?: ReadingHeaderMeta;
  next?: ReadingPageLink;
  outline: CourseContentPageData<CourseEntryKind>["outline"];
  page: CourseContentPageData<CourseEntryKind>["page"];
  previous: ReadingPageLink;
  summary: string;
  title: string;
  workspaces?: readonly AssignmentWorkspaceDefinition[];
}

export function courseReadingPageProps<Kind extends CourseEntryKind>(
  content: CourseContentPageData<Kind>,
  locale: Locale,
  props: Omit<
    CourseReadingPageViewProps,
    "files" | "locale" | "outline" | "page" | "summary" | "title"
  >,
): CourseReadingPageViewProps {
  const entryData = content.entry.data as { summary: string; title: string };
  return {
    ...props,
    locale,
    files: content.files,
    outline: content.outline,
    page: content.page,
    summary: entryData.summary,
    title: entryData.title,
  };
}

export async function loadCourseOverviewContent(
  context: CourseRouteContext,
  currentLocale: string | undefined,
) {
  const content = await loadCourseContentPageData(
    context,
    (course) => course.courseDefinitionSlug,
    "course",
  );
  if (!content) return null;

  return {
    Content: content.Content,
    accessState: content.page.accessState,
    course: content.page.course,
    locale: getLocale(currentLocale),
    page: content.page,
  };
}

export async function loadWeekReadingContent(
  context: CourseRouteContext,
  weekSlug: string,
  currentLocale: string | undefined,
) {
  const content = await loadCourseContentPageData(
    context,
    (course) => `${course.courseDefinitionSlug}/${weekSlug}`,
    "week",
  );
  if (!content) return null;

  const { course } = content.page;
  const week = course.weeks.find((candidate) => candidate.slug === weekSlug);
  if (!week) throw new Error(`Missing week manifest: ${content.entry.id}`);

  const locale = getLocale(currentLocale);
  const next = startAssignmentLink(week, locale);
  return {
    Content: content.Content,
    ...courseReadingPageProps(content, locale, {
      currentPath: week.href,
      eyebrow: weekEyebrow(course, content.entry.data.weekNumber, locale),
      meta: weekActivityMeta(week, locale),
      previous: courseOverviewLink(course, locale),
      ...(next ? { next } : {}),
    }),
  };
}

export async function loadWeekContentReadingContent(
  context: CourseRouteContext,
  weekSlug: string,
  contentPath: string,
  currentLocale: string | undefined,
) {
  const location = parseCourseWeekContentSubpath(contentPath);
  if (!location) return null;
  if (location.kind === "reading") {
    return loadReadingContent(context, weekSlug, location.slug, currentLocale);
  }
  return (
    (await loadAssignmentContent(context, weekSlug, location.slug, currentLocale)) ??
    loadWeekPageContent(context, weekSlug, location.slug, currentLocale)
  );
}

async function loadWeekPageContent(
  context: CourseRouteContext,
  weekSlug: string,
  pageSlug: string,
  currentLocale: string | undefined,
) {
  const content = await loadCourseContentPageData(
    context,
    (course) => `${course.courseDefinitionSlug}/${weekSlug}/${pageSlug}`,
    "course-page",
  );
  if (!content || content.entry.data.page !== pageSlug) return null;

  const { course } = content.page;
  const week = course.weeks.find((candidate) => candidate.slug === weekSlug);
  if (!week) throw new Error(`Missing week manifest for supplemental page: ${content.entry.id}`);

  const locale = getLocale(currentLocale);
  return {
    Content: content.Content,
    ...courseReadingPageProps(content, locale, {
      currentPath: courseRouteTargetPath({
        route: "courseWeekContent",
        courseRouteKey: buildCourseRouteKey(course.courseDefinitionKey, course.offeringKey),
        week: weekSlug,
        content: pageSlug,
      }),
      eyebrow: weekEyebrow(course, week.number, locale),
      previous: { href: week.href, label: weekOverviewLabel(week, locale) },
    }),
  };
}

async function loadAssignmentContent(
  context: CourseRouteContext,
  weekSlug: string,
  assignmentSlug: string,
  currentLocale: string | undefined,
) {
  const content = await loadCourseContentPageData(
    context,
    (course) => `${course.courseDefinitionSlug}/${weekSlug}/${assignmentSlug}`,
    "assignment",
  );
  if (!content) return null;

  const { course } = content.page;
  const week = course.weeks.find((candidate) => candidate.slug === weekSlug);
  if (!week) throw new Error(`Missing week manifest for assignment: ${content.entry.id}`);

  const assignmentIndex = week.assignments.findIndex((assignment) =>
    content.entry.id.endsWith(`/${assignment.slug}`),
  );
  if (assignmentIndex < 0) return null;
  const previousAssignment =
    assignmentIndex > 0 ? week.assignments[assignmentIndex - 1] : undefined;
  const nextAssignment = assignmentIndex >= 0 ? week.assignments[assignmentIndex + 1] : undefined;
  const locale = getLocale(currentLocale);
  const workspaces = content.entry.data.workspaces;
  // The deadline of the page lives in the learner's own workspace projection, so a
  // route without accepted membership resolves nothing to show.
  const deadline =
    workspaces && "learning" in context
      ? assignmentPageDeadline(context.learning, context.offering, workspaces)
      : undefined;
  return {
    Content: content.Content,
    ...courseReadingPageProps(content, locale, {
      currentPath: week.assignments[assignmentIndex]?.href ?? week.href,
      eyebrow: activityEyebrow(course, week, assignmentIndex, locale),
      meta: assignmentMeta(content.entry.data.estimatedMinutes, content.entry.data.points, locale),
      ...(workspaces ? { workspaces } : {}),
      ...(deadline ? { deadline } : {}),
      previous: previousAssignment
        ? { href: previousAssignment.href, label: previousAssignment.title }
        : { href: week.href, label: weekOverviewLabel(week, locale) },
      ...(nextAssignment
        ? { next: { href: nextAssignment.href, label: nextAssignment.title } }
        : {}),
    }),
  };
}

async function loadReadingContent(
  context: CourseRouteContext,
  weekSlug: string,
  readingSlug: string,
  currentLocale: string | undefined,
) {
  const content = await loadCourseContentPageData(
    context,
    (course) => `${course.courseDefinitionSlug}/${weekSlug}/readings/${readingSlug}`,
    "reading",
  );
  if (!content) return null;

  const { course } = content.page;
  const week = course.weeks.find((candidate) => candidate.slug === weekSlug);
  if (!week) throw new Error(`Missing week manifest for reading: ${content.entry.id}`);

  const readingIndex = week.readings.findIndex((reading) =>
    content.entry.id.endsWith(`/readings/${reading.slug}`),
  );
  if (readingIndex < 0) return null;

  const previousReading = readingIndex > 0 ? week.readings[readingIndex - 1] : undefined;
  const nextReading = week.readings[readingIndex + 1];
  const locale = getLocale(currentLocale);
  return {
    Content: content.Content,
    ...courseReadingPageProps(content, locale, {
      currentPath: week.readings[readingIndex]?.href ?? week.href,
      eyebrow: readingEyebrow(course, week, readingIndex, locale),
      meta: readingMeta(content.entry.data.estimatedMinutes, locale),
      previous: previousReading
        ? { href: previousReading.href, label: previousReading.title }
        : { href: week.href, label: weekOverviewLabel(week, locale) },
      ...(nextReading ? { next: { href: nextReading.href, label: nextReading.title } } : {}),
    }),
  };
}

export async function loadCoursePageReadingContent(
  context: CourseRouteContext,
  pageName: CoursePageName,
  currentLocale: string | undefined,
) {
  const content = await loadCourseContentPageData(
    context,
    (course) => `${course.courseDefinitionSlug}/${pageName}`,
    "course-page",
  );
  if (!content || content.entry.data.page !== pageName) return null;

  const locale = getLocale(currentLocale);
  const { course } = content.page;
  return {
    Content: content.Content,
    ...courseReadingPageProps(content, locale, {
      currentPath: coursePagePath(course, pageName),
      eyebrow: coursePageEyebrow(course, pageName, locale),
      previous: courseOverviewLink(course, locale),
    }),
  };
}

export function courseOverviewLink(course: CourseInfo, locale: Locale) {
  return { href: course.href, label: getMessages(locale).course.overview };
}

export function coursePageEyebrow(
  course: CourseInfo,
  page: CoursePageName,
  locale: Locale,
): string {
  const copy = getMessages(locale).course;
  const label = page === "announcements" ? copy.updates : copy.resources;
  return `${course.code} · ${label}`;
}

export function coursePagePath(course: CourseInfo, page: CoursePageName): AppPath {
  return courseRouteTargetPath({
    route: "coursePage",
    courseRouteKey: buildCourseRouteKey(course.courseDefinitionKey, course.offeringKey),
    page,
  });
}

export function weekEyebrow(course: CourseInfo, weekNumber: number, locale: Locale): string {
  return `${course.code} · ${getMessages(locale).course.week} ${weekNumber}`;
}

export function activityEyebrow(
  course: CourseInfo,
  week: WeekInfo,
  assignmentIndex: number,
  locale: Locale,
): string {
  const copy = getMessages(locale).course;
  return `${course.code} · ${copy.week} ${week.number} · ${copy.activity} ${assignmentIndex + 1}`;
}

export function readingEyebrow(
  course: CourseInfo,
  week: WeekInfo,
  readingIndex: number,
  locale: Locale,
): string {
  const copy = getMessages(locale).course;
  return `${course.code} · ${copy.week} ${week.number} · ${copy.reading} ${readingIndex + 1}`;
}

export function weekActivityMeta(week: WeekInfo, locale: Locale): ReadingHeaderMeta {
  const copy = getMessages(locale).course;
  const activityLabel = week.assignments.length === 1 ? copy.activity : copy.activities;
  const readingLabel = week.readings.length === 1 ? copy.reading : copy.readings;
  return {
    variant: "inline",
    items: [
      { text: `${week.assignments.length} ${activityLabel}` },
      ...(week.readings.length > 0 ? [{ text: `${week.readings.length} ${readingLabel}` }] : []),
    ],
  };
}

export function assignmentMeta(
  estimatedMinutes: number,
  points: number,
  locale: Locale,
): ReadingHeaderMeta {
  const copy = getMessages(locale).course;
  return {
    variant: "stats",
    items: [
      {
        kind: "duration",
        value: estimatedMinutes,
        label: estimatedMinutes === 1 ? copy.minute : copy.minutes,
      },
      {
        kind: "points",
        value: points,
        label: points === 1 ? copy.point : copy.pointsUnit,
      },
    ],
  };
}

export function readingMeta(estimatedMinutes: number, locale: Locale): ReadingHeaderMeta {
  const copy = getMessages(locale);
  return {
    variant: "inline",
    items: [
      {
        text: `${estimatedMinutes} ${estimatedMinutes === 1 ? copy.course.minute : copy.course.minutes}`,
        icon: "duration",
      },
      { text: copy.reading.material },
    ],
  };
}

export function startAssignmentLink(week: WeekInfo, locale: Locale) {
  const assignment = week.assignments[0];
  return assignment
    ? {
        href: assignment.href,
        label: `${getMessages(locale).course.startActivity} ${assignment.title}`,
      }
    : undefined;
}

export function weekOverviewLabel(week: WeekInfo, locale: Locale): string {
  const copy = getMessages(locale).course;
  return `${copy.week} ${week.number} ${copy.overviewShort}`;
}
