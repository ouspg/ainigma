import { buildCourseRouteKey } from "./identifiers";
import type { Locale } from "../i18n";
import type { LearningActivitySnapshot } from "./repository";
import type { ActivityKind, CourseInfo, ParticipantActivity } from "./types";

function assignmentActivityKind(
  kind: Exclude<LearningActivitySnapshot["kind"], "repository_ready" | "offering_access_granted">,
): Exclude<ActivityKind, "repository" | "course-access"> {
  switch (kind) {
    case "artifact_ready":
      return "artifact";
    case "instance_ready":
      return "instance";
    case "assignment_completed":
      return "completed";
  }
}

export function buildParticipantActivity(
  snapshots: readonly LearningActivitySnapshot[],
  courses: readonly CourseInfo[],
): ParticipantActivity[] {
  const courseByRouteKey = new Map(
    courses.map(
      (course) =>
        [buildCourseRouteKey(course.courseDefinitionKey, course.offeringKey), course] as const,
    ),
  );

  return snapshots.map((snapshot): ParticipantActivity => {
    if (snapshot.kind === "offering_access_granted") {
      const course = courseByRouteKey.get(
        buildCourseRouteKey(snapshot.courseDefinitionKey, snapshot.offeringKey),
      );
      if (!course) {
        throw new Error(
          `Learning workspace returned activity ${snapshot.eventId} for non-member offering ${snapshot.offeringKey}`,
        );
      }
      return {
        id: String(snapshot.eventId),
        eventId: snapshot.eventId,
        offeringKey: snapshot.offeringKey,
        courseDefinitionKey: snapshot.courseDefinitionKey,
        occurredAt: snapshot.occurredAt,
        href: course.href,
        isCleared: snapshot.isCleared,
        assignmentId: null,
        assignmentKey: null,
        kind: "course-access",
      };
    }

    const course = courseByRouteKey.get(
      buildCourseRouteKey(snapshot.courseDefinitionKey, snapshot.offeringKey),
    );
    if (!course) {
      throw new Error(
        `Learning workspace returned activity ${snapshot.eventId} for non-member offering ${snapshot.offeringKey}`,
      );
    }

    const base = {
      id: String(snapshot.eventId),
      eventId: snapshot.eventId,
      offeringKey: snapshot.offeringKey,
      courseDefinitionKey: snapshot.courseDefinitionKey,
      occurredAt: snapshot.occurredAt,
      href: course.href,
      isCleared: snapshot.isCleared,
    };

    if (snapshot.kind === "repository_ready") {
      return {
        ...base,
        assignmentId: null,
        assignmentKey: null,
        kind: "repository",
      };
    }

    return {
      ...base,
      assignmentId: snapshot.assignmentId,
      assignmentKey: snapshot.assignmentKey,
      kind: assignmentActivityKind(snapshot.kind),
    };
  });
}

export function formatActivityDescription(
  activity: ParticipantActivity,
  descriptions: Readonly<Record<ActivityKind, string>>,
): string {
  const description = descriptions[activity.kind];
  switch (activity.kind) {
    case "repository":
      return description;
    case "course-access":
      return description.replace("{offering}", activity.offeringKey);
    case "artifact":
    case "instance":
    case "completed":
      return description.replace("{assignment}", activity.assignmentKey);
  }
}

export function formatActivityTimestamp(occurredAt: string, locale: Locale): string {
  return new Intl.DateTimeFormat(locale === "fi" ? "fi-FI" : "en-GB", {
    dateStyle: "medium",
    timeStyle: "short",
    timeZone: "Europe/Helsinki",
  }).format(new Date(occurredAt));
}
