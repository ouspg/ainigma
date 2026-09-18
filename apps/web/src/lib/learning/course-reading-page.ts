import { getLocale, getMessages, type Locale } from "../i18n";
import type { CourseRouteContext } from "../middleware/request-state";
import { courseRouteTargetPath, type AppPath, type CoursePageName } from "../routes";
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
  const next = startTaskLink(week, locale);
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

export async function loadTaskReadingContent(
  context: CourseRouteContext,
  weekSlug: string,
  taskSlug: string,
  currentLocale: string | undefined,
) {
  const content = await loadCourseContentPageData(
    context,
    (course) => `${course.courseDefinitionSlug}/${weekSlug}/${taskSlug}`,
    "task",
  );
  if (!content) return null;

  const { course } = content.page;
  const week = course.weeks.find((candidate) => candidate.slug === weekSlug);
  if (!week) throw new Error(`Missing week manifest for task: ${content.entry.id}`);

  const taskIndex = week.tasks.findIndex((task) => content.entry.id.endsWith(`/${task.slug}`));
  const previousTask = taskIndex > 0 ? week.tasks[taskIndex - 1] : undefined;
  const nextTask = taskIndex >= 0 ? week.tasks[taskIndex + 1] : undefined;
  const locale = getLocale(currentLocale);
  return {
    Content: content.Content,
    ...courseReadingPageProps(content, locale, {
      currentPath: week.tasks[taskIndex]?.href ?? week.href,
      eyebrow: activityEyebrow(course, week, taskIndex, locale),
      meta: taskMeta(content.entry.data.estimatedMinutes, content.entry.data.points, locale),
      previous: previousTask
        ? { href: previousTask.href, label: previousTask.title }
        : { href: week.href, label: weekOverviewLabel(week, locale) },
      ...(nextTask ? { next: { href: nextTask.href, label: nextTask.title } } : {}),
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
    offeringKey: course.offeringKey,
    page,
  });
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
    ? {
        href: task.href,
        label: `${getMessages(locale).course.startActivity} ${task.title}`,
      }
    : undefined;
}

export function weekOverviewLabel(week: WeekInfo, locale: Locale): string {
  const copy = getMessages(locale).course;
  return `${copy.week} ${week.number} ${copy.overviewShort}`;
}
