import type { CoursePageData, LearningShellData } from "./catalog";
import { getCoursePageData, getLearningShellData } from "./catalog";
import { getLocale, getMessages, type AppMessages, type Locale } from "../i18n";
import type { CourseRouteContext, ParticipantRouteContext } from "../middleware/request-state";

export interface LearningPageContext {
  copy: AppMessages;
  locale: Locale;
  shell: LearningShellData;
  workspace: LearningShellData["workspace"];
}

export async function loadCoursePageData(context: CourseRouteContext): Promise<CoursePageData> {
  if (!("profile" in context)) {
    return getCoursePageData({
      accessState: context.accessState,
      availableOfferings: context.offerings,
      offering: context.offering,
    });
  }

  return getCoursePageData({
    accessState: context.accessState,
    availableOfferings: context.offerings,
    learning: context.learning,
    offering: context.offering,
    profile: context.profile,
  });
}

export async function loadLearningShellData(
  context: ParticipantRouteContext,
): Promise<LearningShellData> {
  return getLearningShellData(context.profile, context.offerings, context.learning);
}

export async function loadLearningPageContext(
  context: ParticipantRouteContext,
  currentLocale: string | undefined,
): Promise<LearningPageContext> {
  const shell = await loadLearningShellData(context);
  const locale = getLocale(currentLocale);
  return {
    copy: getMessages(locale),
    locale,
    shell,
    workspace: shell.workspace,
  };
}
