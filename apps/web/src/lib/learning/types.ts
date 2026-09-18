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

export const agendaItemTypes = ["lab", "reading", "setup"] as const;
export const agendaStatuses = ["todo", "in-progress", "completed"] as const;
export const activityKinds = ["attempt", "grading", "artifact", "instance"] as const;

export type AgendaItemType = (typeof agendaItemTypes)[number];
export type AgendaStatus = (typeof agendaStatuses)[number];
export type ActivityKind = (typeof activityKinds)[number];

interface CourseOverviewFields {
  code: string;
  title: string;
  summary: string;
  tone: CourseTone;
}

export interface CourseSchedule {
  startDate: string;
  endDate: string;
}

interface AssignmentDefinition {
  slug: string;
  title: string;
  summary: string;
  estimatedMinutes: number;
  points: number;
}

export interface AssignmentInfo extends AssignmentDefinition {
  href: AppPath;
}

interface WeekDefinition {
  slug: string;
  number: number;
  title: string;
  summary: string;
  assignments: readonly AssignmentDefinition[];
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
  assignmentCount: number;
}

export interface WeekInfo extends Omit<WeekDefinition, "assignments"> {
  href: AppPath;
  assignments: readonly AssignmentInfo[];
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

export interface CourseLearnerState {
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
  courseDefinitionReleaseId: CourseDefinitionReleaseId;
  navMark: string;
  href: AppPath;
  catalogUrl?: ExternalUrl;
  weeks: readonly WeekInfo[];
  pages: readonly CoursePageInfo[];
  assignmentCount: number;
  learner?: CourseLearnerState;
}

export interface AgendaItem {
  id: string;
  offeringKey: CourseOfferingKey;
  type: AgendaItemType;
  title: string;
  supporting: string;
  dueLabel: string;
  href: AppPath;
  status: AgendaStatus;
}

export interface Announcement {
  id: string;
  offeringKey: CourseOfferingKey;
  title: string;
  timeLabel: string;
  href: AppPath;
}

export interface LearnerActivity {
  id: string;
  offeringKey: CourseOfferingKey;
  kind: ActivityKind;
  title: string;
  description: string;
  timeLabel: string;
  occurredAt: string;
  href: AppPath;
  isUnread: boolean;
  isRecent: boolean;
}

export interface StudentProfile {
  displayName: string;
  firstName: string;
}

export interface AcademicTerm {
  label: string;
  dateLabel: string;
  currentWeek: number;
  weekCount: number;
  completedActivities: number;
  totalActivities: number;
}

export interface LearningWorkspace {
  profile: StudentProfile;
  term: AcademicTerm;
  courses: CourseInfo[];
  agenda: AgendaItem[];
  announcements: Announcement[];
  activity: LearnerActivity[];
}
