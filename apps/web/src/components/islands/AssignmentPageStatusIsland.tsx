import { useCallback, useEffect, useRef, useState } from "react";
import { createPortal } from "react-dom";
import { HStack } from "@astryxdesign/core/Stack";
import { StatusDot } from "@astryxdesign/core/StatusDot";
import { Text } from "@astryxdesign/core/Text";
import { CalendarClock, CircleCheck } from "lucide-react";
import { assignmentPageStatusNavId } from "../../lib/assignment-workspace/anchors";
import { loadAssignmentWorkspace } from "../../lib/assignment-workspace/client";
import {
  ASSIGNMENT_WORKSPACE_CHANGED_EVENT,
  type AssignmentWorkspaceChangedDetail,
} from "../../lib/assignment-workspace/events";
import { getMessages, type Locale } from "../../lib/i18n";
import type { CourseStatus } from "../../lib/learning/course-grammar";
import type { CourseRouteKey } from "../../lib/learning/identifiers";
import { formatAssignmentDeadline } from "../../lib/progress/format-assignment-deadline";

interface Props {
  assignmentKey: string;
  courseRouteKey: CourseRouteKey;
  locale: Locale;
  titleLabel: string;
  /** The assignment-page stats row that carries the page's single deadline box. */
  deadlineTargetId?: string;
}

type PageStatus = CourseStatus | "loading" | "unavailable";
type PageState =
  | { status: "loading" | "unavailable"; effectiveDeadline: undefined }
  | { status: CourseStatus; effectiveDeadline: string | null };
type StatusCopy = ReturnType<typeof getMessages>;

export function assignmentPageStatusPresentation(status: PageStatus, copy: StatusCopy) {
  switch (status) {
    case "not-started":
      return { label: copy.course.status[status], variant: "neutral" as const };
    case "in-progress":
      return { label: copy.course.status[status], variant: "accent" as const };
    case "completed":
      return { label: copy.course.status[status], variant: "success" as const };
    case "loading":
      return { label: copy.assignmentWorkspace.state.loading, variant: "neutral" as const };
    case "unavailable":
      return { label: copy.assignmentWorkspace.state.unavailable, variant: "error" as const };
  }
}

function StatusLine({
  status,
  copy,
  titleLabel,
  inCard = false,
}: {
  status: PageStatus;
  copy: StatusCopy;
  titleLabel?: string;
  inCard?: boolean;
}) {
  const { label, variant } = assignmentPageStatusPresentation(status, copy);
  return (
    <HStack gap={2} vAlign="center" wrap="wrap">
      {titleLabel && (
        <Text type="supporting" color="secondary">
          {titleLabel}
        </Text>
      )}
      {inCard && status === "completed" ? (
        <CircleCheck size={16} aria-hidden="true" />
      ) : (
        <StatusDot label={label} variant={variant} />
      )}
      <Text type="supporting" weight="medium" aria-live="polite">
        {label}
      </Text>
    </HStack>
  );
}

/** The one deadline of an assignment page, rendered at the level of its points and duration. */
function DeadlineBox({
  effectiveDeadline,
  copy,
  locale,
}: {
  effectiveDeadline: string | null;
  copy: StatusCopy;
  locale: Locale;
}) {
  return (
    <HStack className="assignment-stat" gap={1} padding={1} hAlign="center" vAlign="center">
      <CalendarClock className="assignment-stat-icon" size={14} aria-hidden="true" />
      {effectiveDeadline === null ? (
        <Text type="supporting" weight="semibold">
          {copy.assignmentWorkspace.deadlineUnset}
        </Text>
      ) : (
        <>
          <Text type="supporting" color="secondary">
            {copy.assignmentWorkspace.deadlineShort}
          </Text>
          <Text type="supporting" weight="semibold">
            <time dateTime={effectiveDeadline}>
              {formatAssignmentDeadline(effectiveDeadline, locale)}
            </time>
          </Text>
        </>
      )}
    </HStack>
  );
}

export default function AssignmentPageStatusIsland({
  assignmentKey,
  courseRouteKey,
  locale,
  titleLabel,
  deadlineTargetId,
}: Props) {
  const copy = getMessages(locale);
  const [pageState, setPageState] = useState<PageState>({
    status: "loading",
    effectiveDeadline: undefined,
  });
  const [navTarget, setNavTarget] = useState<HTMLElement | null>(null);
  const [deadlineTarget, setDeadlineTarget] = useState<HTMLElement | null>(null);
  const requestSequence = useRef(0);

  const refresh = useCallback(() => {
    const sequence = ++requestSequence.current;
    void loadAssignmentWorkspace(courseRouteKey, assignmentKey).then((result) => {
      if (sequence !== requestSequence.current) return;
      setPageState(
        result?.workspace.assignmentKey === assignmentKey
          ? {
              status: result.progress.status,
              effectiveDeadline: result.progress.effectiveDeadline,
            }
          : { status: "unavailable", effectiveDeadline: undefined },
      );
    });
  }, [assignmentKey, courseRouteKey]);

  useEffect(() => {
    setNavTarget(document.getElementById(assignmentPageStatusNavId(assignmentKey)));
    setDeadlineTarget(deadlineTargetId ? document.getElementById(deadlineTargetId) : null);
    refresh();
    const onChanged = (event: Event) => {
      const detail = (event as CustomEvent<AssignmentWorkspaceChangedDetail>).detail;
      if (detail?.courseRouteKey === courseRouteKey && detail.assignmentKey === assignmentKey) {
        refresh();
      }
    };
    const onVisible = () => {
      if (document.visibilityState === "visible") refresh();
    };
    window.addEventListener(ASSIGNMENT_WORKSPACE_CHANGED_EVENT, onChanged);
    window.addEventListener("pageshow", refresh);
    document.addEventListener("visibilitychange", onVisible);
    return () => {
      requestSequence.current += 1;
      window.removeEventListener(ASSIGNMENT_WORKSPACE_CHANGED_EVENT, onChanged);
      window.removeEventListener("pageshow", refresh);
      document.removeEventListener("visibilitychange", onVisible);
    };
  }, [assignmentKey, courseRouteKey, deadlineTargetId, refresh]);

  useEffect(() => {
    const card = navTarget?.closest(".assignment-nav-card");
    if (card instanceof HTMLElement) card.dataset.status = pageState.status;
  }, [navTarget, pageState.status]);

  return (
    <>
      <StatusLine status={pageState.status} copy={copy} titleLabel={titleLabel} />
      {navTarget &&
        createPortal(<StatusLine status={pageState.status} copy={copy} inCard />, navTarget)}
      {deadlineTarget &&
        pageState.effectiveDeadline !== undefined &&
        createPortal(
          <DeadlineBox
            effectiveDeadline={pageState.effectiveDeadline}
            copy={copy}
            locale={locale}
          />,
          deadlineTarget,
        )}
    </>
  );
}
