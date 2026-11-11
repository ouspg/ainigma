import { defaultLocale, locales, type Locale } from "../i18n";
import type { CoursePageName } from "../learning/course-grammar";
import type { CourseRouteKey } from "../learning/identifiers";
import { asAppPath, type AppPath } from "./policy";
import { routes } from "./registry";

function splitSuffix(path: string): { pathname: string; suffix: string } {
  const suffixIndex = path.search(/[?#]/);
  return suffixIndex < 0
    ? { pathname: path, suffix: "" }
    : { pathname: path.slice(0, suffixIndex), suffix: path.slice(suffixIndex) };
}

export function canonicalPath(path: string): AppPath {
  const { pathname, suffix } = splitSuffix(path);
  for (const locale of locales) {
    if (locale === defaultLocale) continue;
    const prefix = `/${locale}`;
    if (pathname === prefix) return asAppPath(`/${suffix}`);
    if (pathname.startsWith(`${prefix}/`)) {
      return asAppPath(`${pathname.slice(prefix.length)}${suffix}`);
    }
  }
  return asAppPath(`${pathname}${suffix}`);
}

export function localizedPath(locale: Locale, path: AppPath): AppPath {
  const canonical = canonicalPath(path);
  if (locale === defaultLocale) return canonical;

  const { pathname, suffix } = splitSuffix(canonical);
  return asAppPath(pathname === "/" ? `/${locale}/${suffix}` : `/${locale}${pathname}${suffix}`);
}

export type CourseRouteTarget =
  | { route: "course"; courseRouteKey: CourseRouteKey }
  | { route: "coursePage"; courseRouteKey: CourseRouteKey; page: CoursePageName }
  | { route: "courseWeek"; courseRouteKey: CourseRouteKey; week: string }
  | {
      route: "courseWeekContent";
      content: string;
      courseRouteKey: CourseRouteKey;
      week: string;
    };

export function courseRouteTargetPath(target: CourseRouteTarget): AppPath {
  switch (target.route) {
    case "course":
      return routes.course.path(target);
    case "coursePage":
      return target.page === "announcements"
        ? routes.courseAnnouncements.path(target)
        : routes.courseMaterials.path(target);
    case "courseWeek":
      return routes.courseWeek.path(target);
    case "courseWeekContent":
      return routes.courseWeekContent.path(target);
  }
}
