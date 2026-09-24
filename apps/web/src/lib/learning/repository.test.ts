import { describe, expect, it } from "vite-plus/test";
import { parseLearningSnapshot } from "./repository";

const response = {
  as_of: "2026-09-18T12:00:00+00:00",
  courses: [
    {
      offering_key: "test-course-a-local",
      course_definition_key: "test-course-a",
      course_definition_release_id: "60000000-0000-0000-0000-000000000001",
      starts_at: "2026-08-24T00:00:00+00:00",
      ends_at: "2026-12-13T00:00:00+00:00",
      required_activities_completed: 1,
      required_activities_total: 3,
      earned_points_numerator: "2",
      earned_points_denominator: "1",
      available_points_numerator: "6",
      available_points_denominator: "1",
      progress_percent: 33,
      progress_status: "in_progress",
    },
  ],
  announcements: [
    {
      id: "70000000-0000-4000-8000-000000000001",
      offering_key: "test-course-a-local",
      course_definition_key: "test-course-a",
      title: "Welcome",
      published_at: "2026-08-24T08:00:00+00:00",
    },
  ],
  assignments: [],
  activity: [
    {
      event_id: 42,
      offering_key: "test-course-a-local",
      course_definition_key: "test-course-a",
      assignment_id: "90000000-0000-4000-8000-000000000001",
      assignment_key: "investigation-flag",
      activity_kind: "artifact_ready",
      occurred_at: "2026-09-18T11:55:00+00:00",
      is_cleared: false,
    },
    {
      event_id: 43,
      offering_key: "test-course-a-local",
      course_definition_key: "test-course-a",
      assignment_id: null,
      assignment_key: null,
      activity_kind: "repository_ready",
      occurred_at: "2026-09-18T11:56:00+00:00",
      is_cleared: false,
    },
    {
      event_id: 44,
      offering_key: "test-course-a-local",
      course_definition_key: "test-course-a",
      assignment_id: null,
      assignment_key: null,
      activity_kind: "course_access_granted",
      occurred_at: "2026-09-18T11:57:00+00:00",
      is_cleared: false,
    },
    {
      event_id: 45,
      offering_key: "test-course-a-local",
      course_definition_key: "test-course-a",
      assignment_id: "90000000-0000-4000-8000-000000000001",
      assignment_key: "investigation-flag",
      activity_kind: "assignment_completed",
      occurred_at: "2026-09-18T11:58:00+00:00",
      is_cleared: false,
    },
  ],
};

describe("learning workspace repository", () => {
  it("validates and maps the database projection", () => {
    const snapshot = parseLearningSnapshot(response);

    expect(snapshot.courseOfferings[0]).toMatchObject({
      offeringKey: "test-course-a-local",
      courseDefinitionKey: "test-course-a",
      progress: 33,
      status: "in-progress",
    });
    expect(snapshot.announcements[0]).toMatchObject({ title: "Welcome" });
    expect(snapshot.activity[0]).toEqual({
      eventId: 42,
      offeringKey: "test-course-a-local",
      courseDefinitionKey: "test-course-a",
      assignmentId: "90000000-0000-4000-8000-000000000001",
      assignmentKey: "investigation-flag",
      kind: "artifact_ready",
      occurredAt: "2026-09-18T11:55:00+00:00",
      isCleared: false,
    });
    expect(snapshot.activity[1]).toEqual({
      eventId: 43,
      offeringKey: "test-course-a-local",
      courseDefinitionKey: "test-course-a",
      assignmentId: null,
      assignmentKey: null,
      kind: "repository_ready",
      occurredAt: "2026-09-18T11:56:00+00:00",
      isCleared: false,
    });
    expect(snapshot.activity[2]).toEqual({
      eventId: 44,
      offeringKey: "test-course-a-local",
      courseDefinitionKey: "test-course-a",
      assignmentId: null,
      assignmentKey: null,
      kind: "course_access_granted",
      occurredAt: "2026-09-18T11:57:00+00:00",
      isCleared: false,
    });
    expect(snapshot.activity[3]).toMatchObject({
      eventId: 45,
      assignmentKey: "investigation-flag",
      kind: "assignment_completed",
    });
  });

  it("rejects a malformed database contract", () => {
    expect(() =>
      parseLearningSnapshot({
        ...response,
        courses: [{ ...response.courses[0], earned_points_denominator: "0" }],
      }),
    ).toThrow();
  });

  it("accepts a rolling offering awaiting its first compiler release", () => {
    const snapshot = parseLearningSnapshot({
      ...response,
      courses: [{ ...response.courses[0], course_definition_release_id: null }],
    });

    expect(snapshot.courseOfferings[0]?.courseDefinitionReleaseId).toBeNull();
  });
});
