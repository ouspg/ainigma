import { getMessages, type Locale } from "../i18n";
import { routes, type AppPath, type CoursePageName } from "../routes";
import { loadCourseContentPageData, type CourseContentPageData } from "./course-content";
import type { CourseEntry } from "./course-manifest";
import type { CourseInfo, WeekInfo } from "./types";

type CourseEntryKind = CourseEntry["data"]["kind"];

interface ReadingPageLink {
  href: AppPath;
  label: string;
}

export interface CourseReadingPageViewProps {
  currentPath: AppPath;
  eyebrow: string;
  locale: Locale;
  meta?: string[];
  next?: ReadingPageLink;
  outline: CourseContentPageData<CourseEntryKind>["outline"];
  page: CourseContentPageData<CourseEntryKind>["page"];
  previous: ReadingPageLink;
  summary: string;
  title: string;
}

export function courseReadingPageProps<Kind extends CourseEntryKind>(
  content: CourseContentPageData<Kind>,
  locale: Locale,
  props: Omit<CourseReadingPageViewProps, "locale" | "outline" | "page" | "summary" | "title">,
): CourseReadingPageViewProps {
  const entryData = content.entry.data as { summary: string; title: string };
  return {
    ...props,
    locale,
    outline: content.outline,
    page: content.page,
    summary: entryData.summary,
    title: entryData.title,
  };
}

export async function loadCoursePageReadingContent(
  locals: App.Locals,
  pageName: CoursePageName,
  locale: Locale,
) {
  const content = await loadCourseContentPageData(
    locals,
    (course) => `${course.courseDefinitionSlug}/${pageName}`,
    "course-page",
  );
  if (!content || content.entry.data.page !== pageName) return null;

  const { course } = content.page;
  return {
    Content: content.Content,
    props: courseReadingPageProps(content, locale, {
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
  return routes.coursePage.path({ offeringKey: course.offeringKey, page });
}

export function weekEyebrow(course: CourseInfo, weekNumber: number, locale: Locale): string {
  return `${course.code} · ${getMessages(locale).course.week} ${weekNumber}`;
}

export function activityEyebrow(
  course: CourseInfo,
  week: WeekInfo,
  taskIndex: number,
  locale: Locale,
): string {
  const copy = getMessages(locale).course;
  return `${course.code} · ${copy.week} ${week.number} · ${copy.activity} ${taskIndex + 1}`;
}

export function weekActivityMeta(week: WeekInfo, locale: Locale): string[] {
  const copy = getMessages(locale).course;
  const label = week.tasks.length === 1 ? copy.activity : copy.activities;
  return [`${week.tasks.length} ${label}`];
}

export function taskMeta(estimatedMinutes: number, points: number, locale: Locale): string[] {
  const copy = getMessages(locale).course;
  return [`${estimatedMinutes} ${copy.minutes}`, `${points} ${copy.pointsUnit}`];
}

export function startTaskLink(week: WeekInfo, locale: Locale) {
  const task = week.tasks[0];
  return task
    ? { href: task.href, label: `${getMessages(locale).course.startActivity} ${task.title}` }
    : undefined;
}

export function weekOverviewLabel(week: WeekInfo, locale: Locale): string {
  const copy = getMessages(locale).course;
  return `${copy.week} ${week.number} ${copy.overviewShort}`;
}
