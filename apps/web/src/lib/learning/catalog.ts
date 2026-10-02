import type { MarkdownHeading } from "astro";
import { courseRouteTargetPath, courseWeekContentSubpath, routes } from "../routes";
import type { ActivityOutlineEntry } from "../markdown/satteri-activity-outline";
import type {
  Announcement,
  CourseInfo,
  DashboardAssignment,
  LearningWorkspace,
  NextActivity,
  StudentProfile,
} from "./types";
import type {
  CourseOfferingSnapshot,
  LearningAssignmentSnapshot,
  LearningAnnouncementSnapshot,
  LearningSnapshot,
} from "./repository";
import { buildLearnerActivity } from "./activity";
import { COURSE_DEFINITION_BY_KEY, type PublishedCourseDefinition } from "./course-manifest";
import { buildCourseRouteKey } from "./identifiers";
import type {
  AvailableCourseOffering,
  CourseAccessState,
  CourseOfferingReference,
} from "../learning/course-access";
function courseForAnnouncement(
  item: LearningAnnouncementSnapshot,
  courseByRouteKey: Map<ReturnType<typeof buildCourseRouteKey>, CourseInfo>,
): CourseInfo {
  const course = courseByRouteKey.get(
    buildCourseRouteKey(item.courseDefinitionKey, item.offeringKey),
  );
  if (!course) {
    throw new Error(
      `Learning workspace returned announcement ${item.id} for non-member offering ${item.offeringKey}`,
    );
  }
  return course;
}

function dashboardAssignment(
  item: LearningAssignmentSnapshot,
  courseByRouteKey: Map<ReturnType<typeof buildCourseRouteKey>, CourseInfo>,
): DashboardAssignment {
  const course = courseByRouteKey.get(
    buildCourseRouteKey(item.courseDefinitionKey, item.offeringKey),
  );
  if (!course) {
    throw new Error(
      `Learning workspace returned assignment ${item.id} for non-member offering ${item.offeringKey}`,
    );
  }

  for (const week of course.weeks) {
    for (const assignment of week.assignments) {
      const link = assignment.assignmentLinks?.find(
        (candidate) => candidate.assignmentKey === item.assignmentKey,
      );
      if (!link) continue;
      const hasParts = (assignment.assignmentLinks?.length ?? 0) > 1;
      return {
        id: item.id,
        offeringKey: item.offeringKey,
        courseDefinitionKey: item.courseDefinitionKey,
        title: hasParts ? (link.navLabel ?? assignment.title) : assignment.title,
        supporting: `${course.title} · ${hasParts ? assignment.title : week.title}`,
        effectiveDeadline: item.effectiveDeadline,
        href: link.anchor ? `${assignment.href}#${link.anchor}` : assignment.href,
        status: item.status,
      };
    }
  }

  // Operational assignments can be published ahead of their authored page.
  // Keep them visible while providing a route into the owning course.
  return {
    id: item.id,
    offeringKey: item.offeringKey,
    courseDefinitionKey: item.courseDefinitionKey,
    title: item.assignmentKey.replace(/[-_]+/g, " "),
    supporting: course.title,
    effectiveDeadline: item.effectiveDeadline,
    href: course.href,
    status: item.status,
  };
}

function nextActivity(
  offering: CourseOfferingReference,
  definition: PublishedCourseDefinition,
  snapshot: CourseOfferingSnapshot,
): NextActivity {
  const courseRouteKey = buildCourseRouteKey(offering.courseDefinitionKey, offering.offeringKey);
  const week = definition.weeks.find((candidate) => candidate.assignments.length > 0);
  const assignment = week?.assignments[0];
  const href =
    week && assignment
      ? routes.courseWeekContent.path({
          content: courseWeekContentSubpath({ kind: "assignment", slug: assignment.slug }),
          courseRouteKey,
          week: week.slug,
        })
      : routes.course.path({ courseRouteKey });
  const totalSteps = Math.max(snapshot.totalActivities, 1);

  return {
    eyebrow: week ? `Week ${week.number} · ${week.title}` : definition.code,
    title: assignment?.title ?? definition.title,
    description: assignment?.summary ?? definition.summary,
    href,
    estimatedMinutes: assignment?.estimatedMinutes ?? 0,
    completedSteps: Math.min(snapshot.completedActivities, totalSteps),
    totalSteps,
    savedLabel: `${snapshot.progress}%`,
  };
}

function buildCourse(
  offering: CourseOfferingReference,
  snapshot?: CourseOfferingSnapshot,
): CourseInfo {
  const courseRouteKey = buildCourseRouteKey(offering.courseDefinitionKey, offering.offeringKey);
  const definition = COURSE_DEFINITION_BY_KEY.get(offering.courseDefinitionKey);
  if (!definition || definition.draft) {
    throw new Error(
      `Missing published course definition ${offering.courseDefinitionKey} for offering ${offering.offeringKey}`,
    );
  }
  if (snapshot && snapshot.courseDefinitionKey !== offering.courseDefinitionKey) {
    throw new Error(
      `Course definition mismatch for ${offering.offeringKey}: ` +
        `${offering.courseDefinitionKey} !== ${snapshot.courseDefinitionKey}`,
    );
  }
  if (snapshot && snapshot.courseDefinitionReleaseId !== offering.courseDefinitionReleaseId) {
    throw new Error(
      `Course definition release mismatch for ${offering.offeringKey}: ` +
        `${offering.courseDefinitionReleaseId} !== ${snapshot.courseDefinitionReleaseId}`,
    );
  }
  const weeks = definition.weeks.map((week) => {
    const assignments = week.assignments.map((assignment) => ({
      ...assignment,
      href: routes.courseWeekContent.path({
        content: courseWeekContentSubpath({ kind: "assignment", slug: assignment.slug }),
        courseRouteKey,
        week: week.slug,
      }),
    }));
    const readings = week.readings.map((reading) => ({
      ...reading,
      href: routes.courseWeekContent.path({
        content: courseWeekContentSubpath({ kind: "reading", slug: reading.slug }),
        courseRouteKey,
        week: week.slug,
      }),
    }));
    const pages = (week.pages ?? []).map((page) => ({
      ...page,
      href: routes.courseWeekContent.path({
        content: page.slug,
        courseRouteKey,
        week: week.slug,
      }),
    }));
    const navigation = week.navigation
      ? week.navigation.map((item) => ({
          ...item,
          href: routes.courseWeekContent.path({
            content:
              item.kind === "assignment"
                ? courseWeekContentSubpath({ kind: "assignment", slug: item.slug })
                : item.slug,
            courseRouteKey,
            week: week.slug,
          }),
        }))
      : [
          ...assignments.map((assignment) => ({ ...assignment, kind: "assignment" as const })),
          ...pages.map((page) => ({ ...page, kind: "page" as const })),
        ];

    return {
      ...week,
      href: routes.courseWeek.path({ courseRouteKey, week: week.slug }),
      assignments,
      readings,
      pages,
      navigation,
    };
  });
  const pages = definition.pages.map((page) => ({
    ...page,
    href: courseRouteTargetPath({
      route: "coursePage",
      courseRouteKey,
      page: page.page,
    }),
  }));

  return {
    offeringKey: offering.offeringKey,
    courseDefinitionSlug: definition.courseDefinitionSlug,
    courseDefinitionKey: definition.courseDefinitionKey,
    courseDefinitionReleaseId: offering.courseDefinitionReleaseId,
    code: definition.code,
    navMark: definition.navMark,
    title: definition.title,
    summary: definition.summary,
    href: routes.course.path({ courseRouteKey }),
    ...(definition.catalogUrl ? { catalogUrl: definition.catalogUrl } : {}),
    tone: definition.tone,
    weeks,
    pages,
    assignmentCount: definition.assignmentCount,
    ...(snapshot
      ? {
          learner: {
            schedule: {
              startDate: snapshot.startDate,
              endDate: snapshot.endDate,
            },
            progress: snapshot.progress,
            status: snapshot.status,
            earnedPoints: snapshot.earnedPoints,
            availablePoints: snapshot.availablePoints,
            weekStatuses: {},
            nextActivity: nextActivity(offering, definition, snapshot),
          },
        }
      : {}),
  };
}

function compareCourses(left: CourseInfo, right: CourseInfo): number {
  const leftOrder = COURSE_DEFINITION_BY_KEY.get(left.courseDefinitionKey)?.catalogOrder;
  const rightOrder = COURSE_DEFINITION_BY_KEY.get(right.courseDefinitionKey)?.catalogOrder;
  if (leftOrder === undefined || rightOrder === undefined) {
    throw new Error("Cannot order a course without a published definition");
  }
  return (
    leftOrder - rightOrder ||
    left.title.localeCompare(right.title) ||
    left.offeringKey.localeCompare(right.offeringKey)
  );
}

type CoursePageInput =
  | {
      readonly accessState: "anonymous";
      readonly availableOfferings: readonly AvailableCourseOffering[];
      readonly offering: AvailableCourseOffering;
    }
  | {
      readonly accessState: Exclude<CourseAccessState, "anonymous">;
      readonly availableOfferings: readonly AvailableCourseOffering[];
      readonly learning: LearningSnapshot;
      readonly offering: AvailableCourseOffering;
      readonly profile: StudentProfile;
    };

export function getCoursePageData(input: CoursePageInput): CoursePageData {
  const { accessState, availableOfferings, offering } = input;
  const availableCourses = buildCourseCatalog(availableOfferings);
  const availableCourse = availableCourses.find(
    (course) =>
      course.offeringKey === offering.offeringKey &&
      course.courseDefinitionKey === offering.courseDefinitionKey,
  );
  if (!availableCourse) {
    throw new Error(
      `Course offering is missing from the available catalog: ${offering.offeringKey}`,
    );
  }
  const workspace =
    input.accessState === "anonymous"
      ? undefined
      : getLearningWorkspace(input.profile, input.learning);
  const snapshot =
    input.accessState === "anonymous"
      ? undefined
      : input.learning.courseOfferings.find(
          (candidate) =>
            candidate.offeringKey === offering.offeringKey &&
            candidate.courseDefinitionKey === offering.courseDefinitionKey,
        );
  const course = snapshot ? buildCourse(offering, snapshot) : availableCourse;

  if (accessState === "accepted" && !course.learner) {
    throw new Error(`Accepted course access is missing learner state: ${offering.offeringKey}`);
  }

  return {
    accessState,
    course,
    navigationCourses:
      workspace && workspace.courses.length > 0 ? workspace.courses : availableCourses,
    ...(workspace ? { workspace } : {}),
  };
}

/**
 * Available course information comes only from authored course overview files.
 * Learner enrollment and progress snapshots must never be needed to render
 * the signed-out front page.
 */
export function buildCourseCatalog(offerings: readonly AvailableCourseOffering[]): CourseInfo[] {
  return offerings.map((offering) => buildCourse(offering)).sort(compareCourses);
}

export interface LearningShellContext {
  navigationCourses: CourseInfo[];
  workspace?: LearningWorkspace;
}

export interface LearningShellData extends LearningShellContext {
  availableCourses: CourseInfo[];
  workspace: LearningWorkspace;
}

export interface CoursePageData extends LearningShellContext {
  accessState: CourseAccessState;
  course: CourseInfo;
}

export function getLearningShellData(
  profile: StudentProfile,
  availableOfferings: readonly AvailableCourseOffering[],
  learning: LearningSnapshot,
): LearningShellData {
  const availableCourses = buildCourseCatalog(availableOfferings);
  const workspace = getLearningWorkspace(profile, learning);
  return {
    availableCourses,
    navigationCourses: workspace.courses.length > 0 ? workspace.courses : availableCourses,
    workspace,
  };
}

export function getLearningWorkspace(
  profile: StudentProfile,
  learning: LearningSnapshot,
): LearningWorkspace {
  const courses = learning.courseOfferings
    .map((snapshot) => buildCourse(snapshot, snapshot))
    .sort(compareCourses);

  return buildWorkspace(profile, learning, courses);
}

function buildAcademicTerm(learning: LearningSnapshot) {
  const starts = learning.courseOfferings.flatMap(({ startDate }) =>
    startDate === null ? [] : [Date.parse(startDate)],
  );
  const ends = learning.courseOfferings.flatMap(({ endDate }) =>
    endDate === null ? [] : [Date.parse(endDate)],
  );
  const asOf = Date.parse(learning.asOf);
  const start = starts.length > 0 ? Math.min(...starts) : asOf;
  const end = ends.length > 0 ? Math.max(...ends) : start;
  const millisecondsPerWeek = 7 * 24 * 60 * 60 * 1000;
  const currentWeek = Math.max(
    1,
    Math.floor((Math.min(asOf, end) - start) / millisecondsPerWeek) + 1,
  );
  const startYear = new Date(start).getUTCFullYear();
  const endYear = new Date(end).getUTCFullYear();

  return {
    label: startYear === endYear ? String(startYear) : `${startYear}–${endYear}`,
    date: learning.asOf,
    currentWeek,
  };
}

function buildWorkspace(
  profile: StudentProfile,
  learning: LearningSnapshot,
  courses: CourseInfo[],
): LearningWorkspace {
  const courseByRouteKey = new Map(
    courses.map(
      (course) =>
        [buildCourseRouteKey(course.courseDefinitionKey, course.offeringKey), course] as const,
    ),
  );

  return {
    profile,
    term: buildAcademicTerm(learning),
    courses,
    assignments: learning.assignments.map((item) => dashboardAssignment(item, courseByRouteKey)),
    announcements: learning.announcements.map((item): Announcement => {
      const course = courseForAnnouncement(item, courseByRouteKey);
      const announcementPage = course.pages.find((page) => page.page === "announcements");
      return {
        ...item,
        href: announcementPage?.href ?? course.href,
      };
    }),
    activity: buildLearnerActivity(learning.activity, courses),
  };
}

export interface OutlineSection extends MarkdownHeading {
  activityIds: readonly string[];
}

export function buildOutlineSections(
  headings: readonly MarkdownHeading[],
  activityOutline: readonly ActivityOutlineEntry[] | undefined,
): OutlineSection[] {
  const activityIdsByHeading = new Map(
    activityOutline?.map(({ activityIds, headingIndex }) => [headingIndex, activityIds] as const),
  );

  return headings
    .map((heading, index) => ({ heading, index }))
    .filter(({ heading }) => heading.depth === 2 || heading.depth === 3)
    .map(({ heading, index }) => ({
      ...heading,
      activityIds: activityIdsByHeading.get(index) ?? [],
    }));
}
