import type { ExternalUrl } from "../external-links";
import type { AppPath } from "../routes";
import type { CoursePageName, CourseStatus, CourseTone } from "./course-grammar";
import type {
  CourseDefinitionKey,
  CourseDefinitionReleaseId,
  CourseDefinitionSlug,
  CourseOfferingKey,
} from "./identifiers";

export type { CourseStatus, CourseTone } from "./course-grammar";

export type ActivityKind = "artifact" | "instance" | "repository" | "course-access" | "completed";

interface CourseOverviewFields {
  code: string;
  title: string;
  summary: string;
  tone: CourseTone;
}

export interface CourseSchedule {
  startDate: string | null;
  endDate: string | null;
}

interface WeekContentDefinition {
  slug: string;
  title: string;
  summary: string;
  estimatedMinutes: number;
}

interface TaskDefinition extends WeekContentDefinition {
  points: number;
  taskLinks?: readonly TaskLinkDefinition[];
}

interface TaskLinkDefinition {
  taskKey: string;
  navLabel?: string;
  anchor?: string;
}

export interface TaskInfo extends TaskDefinition {
  href: AppPath;
}

export interface ReadingInfo extends WeekContentDefinition {
  href: AppPath;
}

interface WeekPageDefinition {
  slug: string;
  title: string;
}

type WeekNavigationDefinition =
  | { kind: "task"; slug: string; title: string }
  | { kind: "page"; slug: string; title: string };

export type WeekNavigationInfo = WeekNavigationDefinition & { href: AppPath };

export interface WeekPageInfo extends WeekPageDefinition {
  href: AppPath;
}

interface WeekDefinition {
  slug: string;
  number: number;
  title: string;
  summary: string;
  tasks: readonly TaskDefinition[];
  readings: readonly WeekContentDefinition[];
  pages?: readonly WeekPageDefinition[];
  navigation?: readonly WeekNavigationDefinition[];
}

interface PageDefinition {
  page: CoursePageName;
  title: string;
  label: string;
}

export interface CourseDefinition extends CourseOverviewFields {
  courseDefinitionSlug: string;
  courseDefinitionKey: string;
  navMark: string;
  catalogUrl: ExternalUrl | null;
  catalogOrder: number;
  draft: boolean;
  weeks: readonly WeekDefinition[];
  pages: readonly PageDefinition[];
  taskCount: number;
}

export interface WeekInfo extends Omit<
  WeekDefinition,
  "tasks" | "readings" | "pages" | "navigation"
> {
  href: AppPath;
  tasks: readonly TaskInfo[];
  readings: readonly ReadingInfo[];
  pages: readonly WeekPageInfo[];
  navigation: readonly WeekNavigationInfo[];
}

export interface CoursePageInfo extends PageDefinition {
  href: AppPath;
}

export interface NextActivity {
  eyebrow: string;
  title: string;
  description: string;
  href: AppPath;
  estimatedMinutes: number;
  completedSteps: number;
  totalSteps: number;
  savedLabel: string;
}

export interface CourseParticipantState {
  schedule: CourseSchedule;
  progress: number;
  status: CourseStatus;
  earnedPoints: number;
  availablePoints: number;
  weekStatuses: Record<string, CourseStatus>;
  nextActivity: NextActivity;
}

/**
 * Canonical course view model used by the catalog, navigation, and learning pages.
 * Learner-only state is present only after membership has been accepted.
 */
export interface CourseInfo extends CourseOverviewFields {
  offeringKey: CourseOfferingKey;
  courseDefinitionSlug: CourseDefinitionSlug;
  courseDefinitionKey: CourseDefinitionKey;
  // A rolling offering awaiting its first compiler release follows the deployed
  // web definition by key; tasks still require a concrete release.
  courseDefinitionReleaseId: CourseDefinitionReleaseId | null;
  navMark: string;
  href: AppPath;
  catalogUrl?: ExternalUrl;
  weeks: readonly WeekInfo[];
  pages: readonly CoursePageInfo[];
  taskCount: number;
  participant?: CourseParticipantState;
}

export interface DashboardTask {
  id: string;
  offeringKey: CourseOfferingKey;
  courseDefinitionKey: CourseDefinitionKey;
  title: string;
  supporting: string;
  effectiveDeadline: string | null;
  href: AppPath;
  status: CourseStatus;
}

export interface Announcement {
  id: string;
  offeringKey: CourseOfferingKey;
  courseDefinitionKey: CourseDefinitionKey;
  title: string;
  publishedAt: string;
  href: AppPath;
}

interface ParticipantActivityBase {
  id: string;
  eventId: number;
  offeringKey: CourseOfferingKey;
  courseDefinitionKey: CourseDefinitionKey;
  occurredAt: string;
  href: AppPath;
  isCleared: boolean;
}

export type ParticipantActivity = ParticipantActivityBase &
  (
    | {
        taskId: string;
        taskKey: string;
        kind: "artifact" | "instance" | "completed";
      }
    | {
        taskId: null;
        taskKey: null;
        kind: "repository" | "course-access";
      }
  );

export interface StudentProfile {
  displayName: string;
  firstName: string;
}

export interface AcademicTerm {
  label: string;
  date: string;
  currentWeek: number;
}

export interface LearningWorkspace {
  profile: StudentProfile;
  term: AcademicTerm;
  courses: CourseInfo[];
  tasks: DashboardTask[];
  announcements: Announcement[];
  activity: ParticipantActivity[];
}
