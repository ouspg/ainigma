import { z } from "astro/zod";
import { isCourseRouteKey, isTaskKey } from "../learning/identifiers";
import {
  memberRole,
  memberStatus,
  scoreEventId,
  type AttemptCursor,
  type StaffMember,
} from "./data";

const dateTime = z.iso.datetime({ offset: true });
const id = z.uuid();
const scoreCursorSchema = z
  .string()
  .regex(/^[1-9]\d{0,15}$/)
  .transform(Number)
  .pipe(scoreEventId);

export type StaffSection = "members" | "attempts" | "grades";

interface StaffView {
  offering: string;
  section: StaffSection;
  attemptId: string | undefined;
  before: AttemptCursor | undefined;
  beforeScore: number | undefined;
  filters: { search: string; role: string; membership: string; task: string };
}

export function readStaffView(params: URLSearchParams): StaffView | null {
  const offering = params.get("offering") ?? "";
  const requestedView = params.get("view");
  const section =
    requestedView === "attempts" || requestedView === "grades" ? requestedView : "members";
  const task = params.get("task") ?? "";
  const attempt = params.get("attempt");
  const before = params.get("before");
  const beforeId = params.get("before_id");
  const scoreCursor = params.get("before_score");
  const beforeScore = scoreCursorSchema.safeParse(scoreCursor).data;
  if (
    (offering && !isCourseRouteKey(offering)) ||
    (task && !isTaskKey(task)) ||
    (attempt !== null && !id.safeParse(attempt).success) ||
    ((before !== null || beforeId !== null) &&
      (!dateTime.safeParse(before).success || !id.safeParse(beforeId).success)) ||
    (scoreCursor !== null && beforeScore === undefined)
  ) {
    return null;
  }
  return {
    offering,
    section,
    attemptId: section === "attempts" ? (attempt ?? undefined) : undefined,
    before: before && beforeId ? { submittedAt: before, submissionId: beforeId } : undefined,
    beforeScore,
    filters: {
      search: (params.get("search") ?? "").trim().slice(0, 100),
      role: memberRole.safeParse(params.get("role")).data ?? "",
      membership: memberStatus.safeParse(params.get("membership")).data ?? "",
      task,
    },
  };
}

export function visibleStaffMembers(
  roster: readonly StaffMember[],
  { search, role, membership }: { search: string; role: string; membership: string },
) {
  const term = search.normalize("NFKC").toLowerCase();
  return roster.filter(
    (member) =>
      (!role || member.role === role) &&
      (!membership || member.status === membership) &&
      member.display_name.normalize("NFKC").toLowerCase().includes(term),
  );
}

export function staffHref(
  path: string,
  params: {
    offering?: string;
    view?: StaffSection;
    task?: string;
    attempt?: string;
    before?: string;
    before_id?: string;
    before_score?: string;
  },
) {
  const query = new URLSearchParams();
  for (const [key, value] of Object.entries(params)) if (value) query.set(key, value);
  return query.size ? `${path}?${query}` : path;
}
