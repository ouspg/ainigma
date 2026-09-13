import type { CoursePageData, LearningShellData } from "./catalog";
import { getCoursePageData, getLearningShellData } from "./catalog";
import { getLocale, getMessages, type AppMessages, type Locale } from "../i18n";

export interface LearningPageContext {
  copy: AppMessages;
  locale: Locale;
  shell: LearningShellData;
  workspace: LearningShellData["workspace"];
}

export async function loadCoursePageData(locals: App.Locals): Promise<CoursePageData | null> {
  const offering = locals.availableCourseOffering;
  if (!offering) return null;

  return getCoursePageData({
    accessState: locals.courseAccessState ?? "anonymous",
    availableOfferings: locals.availableCourseOfferings ?? [offering],
    memberships: locals.courseMemberships ?? [],
    offering,
    ...(locals.profile ? { profile: locals.profile } : {}),
  });
}

export async function loadLearningShellData(locals: App.Locals): Promise<LearningShellData> {
  if (!locals.profile) {
    throw new Error("Authenticated learner pages require a profile in Astro.locals.");
  }

  return getLearningShellData(
    locals.profile,
    locals.courseMemberships ?? [],
    locals.availableCourseOfferings ?? [],
  );
}

export async function loadLearningPageContext(
  locals: App.Locals,
  currentLocale: string | undefined,
): Promise<LearningPageContext> {
  const shell = await loadLearningShellData(locals);
  const locale = getLocale(currentLocale);
  return {
    copy: getMessages(locale),
    locale,
    shell,
    workspace: shell.workspace,
  };
}
