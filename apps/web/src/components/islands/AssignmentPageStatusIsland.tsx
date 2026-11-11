import { useCallback, useEffect, useRef, useState } from "react";
import { createPortal } from "react-dom";
import { HStack } from "@astryxdesign/core/Stack";
import { StatusDot } from "@astryxdesign/core/StatusDot";
import { Text } from "@astryxdesign/core/Text";
import { CircleCheck } from "lucide-react";
import { assignmentPageStatusNavId } from "../../lib/assignment-workspace/anchors";
import { loadAssignmentWorkspace } from "../../lib/assignment-workspace/client";
import {
  ASSIGNMENT_WORKSPACE_CHANGED_EVENT,
  type AssignmentWorkspaceChangedDetail,
} from "../../lib/assignment-workspace/events";
import { getMessages, type Locale } from "../../lib/i18n";
import type { CourseStatus } from "../../lib/learning/course-grammar";
import type { CourseRouteKey } from "../../lib/learning/identifiers";

interface Props {
  assignmentKey: string;
  courseRouteKey: CourseRouteKey;
  locale: Locale;
  titleLabel: string;
}

type PageStatus = CourseStatus | "loading" | "unavailable";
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
      return {
        label: copy.assignmentWorkspace.state.loading,
        variant: "neutral" as const,
      };
    case "unavailable":
      return {
        label: copy.assignmentWorkspace.state.unavailable,
        variant: "error" as const,
      };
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

/** The one deadline of an assignment page is server-rendered with its points and duration. */
export default function AssignmentPageStatusIsland({
  assignmentKey,
  courseRouteKey,
  locale,
  titleLabel,
}: Props) {
  const copy = getMessages(locale);
  const [status, setStatus] = useState<PageStatus>("loading");
  const [navTarget, setNavTarget] = useState<HTMLElement | null>(null);
  const requestSequence = useRef(0);

  const refresh = useCallback(() => {
    const sequence = ++requestSequence.current;
    void loadAssignmentWorkspace(courseRouteKey, assignmentKey).then((outcome) => {
      if (sequence !== requestSequence.current) return;
      setStatus(
        outcome.status === "ok" && outcome.value.workspace.assignmentKey === assignmentKey
          ? outcome.value.progress.status
          : "unavailable",
      );
    });
  }, [assignmentKey, courseRouteKey]);

  useEffect(() => {
    setNavTarget(document.getElementById(assignmentPageStatusNavId(assignmentKey)));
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
  }, [assignmentKey, courseRouteKey, refresh]);

  useEffect(() => {
    const card = navTarget?.closest(".assignment-nav-card");
    if (card instanceof HTMLElement) card.dataset.status = status;
  }, [navTarget, status]);

  return (
    <>
      <StatusLine status={status} copy={copy} titleLabel={titleLabel} />
      {navTarget && createPortal(<StatusLine status={status} copy={copy} inCard />, navTarget)}
    </>
  );
}
