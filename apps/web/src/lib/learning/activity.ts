import type { Locale } from "../i18n";
import type { LearningActivitySnapshot } from "./repository";
import type { ActivityKind, CourseInfo, LearnerActivity } from "./types";

function activityKind(kind: LearningActivitySnapshot["kind"]): ActivityKind {
  switch (kind) {
    case "artifact_ready":
      return "artifact";
    case "vm_ready":
      return "instance";
  }
}

export function buildLearnerActivity(
  snapshots: readonly LearningActivitySnapshot[],
  courses: readonly CourseInfo[],
): LearnerActivity[] {
  const courseByOfferingKey = new Map(
    courses.map((course) => [course.offeringKey, course] as const),
  );

  return snapshots.map((snapshot) => {
    const course = courseByOfferingKey.get(snapshot.offeringKey);
    if (!course) {
      throw new Error(
        `Learning workspace returned activity ${snapshot.eventId} for non-member offering ${snapshot.offeringKey}`,
      );
    }

    return {
      id: String(snapshot.eventId),
      eventId: snapshot.eventId,
      offeringKey: snapshot.offeringKey,
      assignmentId: snapshot.assignmentId,
      assignmentKey: snapshot.assignmentKey,
      kind: activityKind(snapshot.kind),
      occurredAt: snapshot.occurredAt,
      href: course.href,
      isCleared: snapshot.isCleared,
    };
  });
}

export function formatActivityTimestamp(occurredAt: string, locale: Locale): string {
  return new Intl.DateTimeFormat(locale === "fi" ? "fi-FI" : "en-GB", {
    dateStyle: "medium",
    timeStyle: "short",
    timeZone: "Europe/Helsinki",
  }).format(new Date(occurredAt));
}
