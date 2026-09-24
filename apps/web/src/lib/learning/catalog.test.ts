import { describe, expect, it } from "vite-plus/test";
import type { AvailableCourseOffering } from "../auth/course-access";
import { buildLearnerActivity } from "./activity";
import {
  buildOutlineSections,
  buildCourseCatalog,
  getCoursePageData,
  getLearningWorkspace,
} from "./catalog";
import {
  parseCourseDefinitionKey,
  parseCourseDefinitionReleaseId,
  parseCourseOfferingKey,
} from "./identifiers";
import type {
  CourseOfferingSnapshot,
  LearningActivitySnapshot,
  LearningSnapshot,
} from "./repository";

const courseAOfferingKey = parseCourseOfferingKey("local");
const courseADefinitionKey = parseCourseDefinitionKey("test-course-a");
const courseAReleaseId = parseCourseDefinitionReleaseId("60000000-0000-0000-0000-000000000001");

function courseSnapshot(
  offeringKey = courseAOfferingKey,
  overrides: Partial<CourseOfferingSnapshot> = {},
): CourseOfferingSnapshot {
  return {
    offeringKey,
    courseDefinitionKey: courseADefinitionKey,
    courseDefinitionReleaseId: courseAReleaseId,
    startDate: "2026-08-24T00:00:00+00:00",
    endDate: "2026-12-13T00:00:00+00:00",
    progress: 42,
    status: "in-progress",
    earnedPoints: 2,
    availablePoints: 6,
    completedActivities: 1,
    totalActivities: 3,
    ...overrides,
  };
}

function learningSnapshot(
  courseOfferings: readonly CourseOfferingSnapshot[] = [],
  activity: readonly LearningActivitySnapshot[] = [],
): LearningSnapshot {
  return {
    asOf: "2026-09-18T12:00:00+00:00",
    courseOfferings,
    assignments: [],
    announcements: [],
    activity,
  };
}

const courseAOffering: AvailableCourseOffering = {
  offeringKey: courseAOfferingKey,
  courseDefinitionKey: courseADefinitionKey,
  courseDefinitionReleaseId: courseAReleaseId,
  code: "IC00AAAA",
  enrollmentMode: "approval_required",
  startsAt: null,
  endsAt: null,
  externalUrl: null,
};
const profile = { displayName: "Test Learner", firstName: "Test" };

describe("buildCourseCatalog", () => {
  it("keeps courses and activity distinct when definitions share an offering key", () => {
    const courseBOffering: AvailableCourseOffering = {
      ...courseAOffering,
      courseDefinitionKey: parseCourseDefinitionKey("test-course-b"),
    };
    const offerings = [courseAOffering, courseBOffering];
    const page = getCoursePageData({
      accessState: "anonymous",
      availableOfferings: offerings,
      offering: courseBOffering,
    });
    expect(page.course.href).toBe("/courses/test-course-b-local/");

    const activity = buildLearnerActivity(
      [
        {
          eventId: 45,
          offeringKey: courseAOfferingKey,
          courseDefinitionKey: courseBOffering.courseDefinitionKey,
          assignmentId: null,
          assignmentKey: null,
          kind: "course_access_granted",
          occurredAt: "2026-09-18T11:57:00+00:00",
          isCleared: false,
        },
      ],
      buildCourseCatalog(offerings),
    );
    expect(activity[0]?.href).toBe("/courses/test-course-b-local/");
  });

  it("orders the public catalog by authored order with stable title ties", () => {
    const catalog = buildCourseCatalog([
      {
        offeringKey: parseCourseOfferingKey("local-b"),
        courseDefinitionKey: parseCourseDefinitionKey("test-course-b"),
        courseDefinitionReleaseId: parseCourseDefinitionReleaseId(
          "60000000-0000-0000-0000-000000000003",
        ),
        code: "IC00BBBB",
        enrollmentMode: "approval_required",
        startsAt: null,
        endsAt: null,
        externalUrl: null,
      },
      {
        offeringKey: parseCourseOfferingKey("local"),
        courseDefinitionKey: parseCourseDefinitionKey("test-course-a"),
        courseDefinitionReleaseId: parseCourseDefinitionReleaseId(
          "60000000-0000-0000-0000-000000000001",
        ),
        code: "IC00AAAA",
        enrollmentMode: "approval_required",
        startsAt: null,
        endsAt: null,
        externalUrl: null,
      },
      {
        offeringKey: parseCourseOfferingKey("autumn-2026"),
        courseDefinitionKey: parseCourseDefinitionKey("software-hardware-security"),
        courseDefinitionReleaseId: parseCourseDefinitionReleaseId(
          "60000000-0000-0000-0000-000000000004",
        ),
        code: "IC00AJ74",
        enrollmentMode: "approval_required",
        startsAt: null,
        endsAt: null,
        externalUrl: null,
      },
    ]);

    expect(catalog.map((course) => course.courseDefinitionKey)).toEqual([
      "software-hardware-security",
      "test-course-a",
      "test-course-b",
    ]);
    expect(catalog.every((course) => course.learner === undefined)).toBe(true);
    expect(catalog[0]?.href).toBe("/courses/software-hardware-security-autumn-2026/");
    expect(catalog.find((course) => course.courseDefinitionKey === "test-course-a")?.href).toBe(
      "/courses/test-course-a-local/",
    );
  });

  it("uses deployed authored content before a rolling offering's first release", () => {
    const [course] = buildCourseCatalog([{ ...courseAOffering, courseDefinitionReleaseId: null }]);

    expect(course?.courseDefinitionKey).toBe(courseADefinitionKey);
    expect(course?.courseDefinitionReleaseId).toBeNull();
  });
});

describe("getLearningWorkspace", () => {
  it("keeps an empty learner workspace free of enrolled courses and activity", () => {
    const workspace = getLearningWorkspace(
      { displayName: "Test Learner", firstName: "Test" },
      learningSnapshot(),
    );

    expect(workspace.courses).toHaveLength(0);
    expect(workspace.assignments).toHaveLength(0);
    expect(workspace.announcements).toHaveLength(0);
    expect(workspace.activity).toHaveLength(0);
  });

  it("keeps two offerings of one authored definition as separate course spaces", () => {
    const originalOffering = courseSnapshot();
    const secondOfferingKey = parseCourseOfferingKey("retake-local");
    const secondOffering = courseSnapshot(secondOfferingKey, {
      startDate: "2027-01-11T00:00:00+00:00",
      endDate: "2027-05-16T00:00:00+00:00",
    });
    const workspace = getLearningWorkspace(
      { displayName: "Test Learner", firstName: "Test" },
      learningSnapshot([originalOffering, secondOffering]),
    );

    const matchingOfferings = workspace.courses.filter(
      (course) => course.courseDefinitionKey === "test-course-a",
    );
    expect(matchingOfferings).toHaveLength(2);
    expect(new Set(matchingOfferings.map((course) => course.offeringKey))).toEqual(
      new Set(["local", secondOfferingKey]),
    );
    expect(new Set(matchingOfferings.map((course) => course.href)).size).toBe(2);
    expect(new Set(matchingOfferings.map((course) => course.courseDefinitionReleaseId))).toEqual(
      new Set([originalOffering.courseDefinitionReleaseId]),
    );
  });

  it("maps durable readiness events into course activity", () => {
    const workspace = getLearningWorkspace(
      profile,
      learningSnapshot(
        [courseSnapshot()],
        [
          {
            eventId: 42,
            offeringKey: courseAOfferingKey,
            courseDefinitionKey: courseADefinitionKey,
            assignmentId: "90000000-0000-4000-8000-000000000001",
            assignmentKey: "investigation-flag",
            kind: "artifact_ready",
            occurredAt: "2026-09-18T11:55:00+00:00",
            isCleared: false,
          },
        ],
      ),
    );

    expect(workspace.activity).toEqual([
      {
        id: "42",
        eventId: 42,
        offeringKey: courseAOfferingKey,
        courseDefinitionKey: courseADefinitionKey,
        assignmentId: "90000000-0000-4000-8000-000000000001",
        assignmentKey: "investigation-flag",
        kind: "artifact",
        occurredAt: "2026-09-18T11:55:00+00:00",
        href: "/courses/test-course-a-local/",
        isCleared: false,
      },
    ]);
  });

  it("maps repository readiness into course activity without an assignment target", () => {
    const workspace = getLearningWorkspace(
      profile,
      learningSnapshot(
        [courseSnapshot()],
        [
          {
            eventId: 43,
            offeringKey: courseAOfferingKey,
            courseDefinitionKey: courseADefinitionKey,
            assignmentId: null,
            assignmentKey: null,
            kind: "repository_ready",
            occurredAt: "2026-09-18T11:56:00+00:00",
            isCleared: false,
          },
        ],
      ),
    );

    expect(workspace.activity).toEqual([
      {
        id: "43",
        eventId: 43,
        offeringKey: courseAOfferingKey,
        courseDefinitionKey: courseADefinitionKey,
        assignmentId: null,
        assignmentKey: null,
        kind: "repository",
        occurredAt: "2026-09-18T11:56:00+00:00",
        href: "/courses/test-course-a-local/",
        isCleared: false,
      },
    ]);
  });

  it("maps newly granted access before the browser course list refreshes", () => {
    expect(
      buildLearnerActivity(
        [
          {
            eventId: 44,
            offeringKey: courseAOfferingKey,
            courseDefinitionKey: courseADefinitionKey,
            assignmentId: null,
            assignmentKey: null,
            kind: "course_access_granted",
            occurredAt: "2026-09-18T11:57:00+00:00",
            isCleared: false,
          },
        ],
        buildCourseCatalog([courseAOffering]),
      ),
    ).toEqual([
      {
        id: "44",
        eventId: 44,
        offeringKey: courseAOfferingKey,
        courseDefinitionKey: courseADefinitionKey,
        assignmentId: null,
        assignmentKey: null,
        kind: "course-access",
        occurredAt: "2026-09-18T11:57:00+00:00",
        href: "/courses/test-course-a-local/",
        isCleared: false,
      },
    ]);
  });

  it("rejects content state from a different compiler release", () => {
    expect(() =>
      getCoursePageData({
        accessState: "accepted",
        availableOfferings: [courseAOffering],
        learning: learningSnapshot([
          courseSnapshot(courseAOfferingKey, {
            courseDefinitionReleaseId: parseCourseDefinitionReleaseId(
              "60000000-0000-0000-0000-000000000099",
            ),
          }),
        ]),
        offering: courseAOffering,
        profile,
      }),
    ).toThrow("Course definition release mismatch");
  });
});

describe("getCoursePageData", () => {
  const offering = courseAOffering;

  it("uses the same course shape for anonymous and empty learners", () => {
    const anonymous = getCoursePageData({
      accessState: "anonymous",
      availableOfferings: [offering],
      offering,
    });
    const empty = getCoursePageData({
      accessState: "empty",
      availableOfferings: [offering],
      learning: learningSnapshot(),
      offering,
      profile,
    });
    const pending = getCoursePageData({
      accessState: "pending",
      availableOfferings: [offering],
      learning: learningSnapshot(),
      offering,
      profile,
    });

    expect(anonymous.course.learner).toBeUndefined();
    expect(anonymous.workspace).toBeUndefined();
    expect(empty.course.learner).toBeUndefined();
    expect(empty.workspace?.courses).toHaveLength(0);
    expect(empty.navigationCourses).toEqual(anonymous.navigationCourses);
    expect(pending.accessState).toBe("pending");
    expect(pending.course.learner).toBeUndefined();
  });

  it("adds learner state only for accepted membership", () => {
    const accepted = getCoursePageData({
      accessState: "accepted",
      availableOfferings: [offering],
      learning: learningSnapshot([courseSnapshot()]),
      offering,
      profile,
    });

    expect(accepted.course.learner?.progress).toBe(42);
    expect(accepted.workspace?.courses).toHaveLength(1);
    expect(accepted.navigationCourses).toEqual(accepted.workspace?.courses);
  });
});

describe("buildOutlineSections", () => {
  it("keeps reader-facing headings and attaches their activity identifiers", () => {
    const outline = buildOutlineSections(
      [
        { depth: 1, slug: "title", text: "Title" },
        { depth: 2, slug: "observe", text: "Observe" },
        { depth: 3, slug: "verify", text: "Verify" },
        { depth: 4, slug: "aside", text: "Aside" },
      ],
      [
        { headingIndex: 1, activityIds: ["packet-investigation"] },
        { headingIndex: 2, activityIds: ["packet-flag"] },
      ],
    );

    expect(outline).toEqual([
      {
        depth: 2,
        slug: "observe",
        text: "Observe",
        activityIds: ["packet-investigation"],
      },
      { depth: 3, slug: "verify", text: "Verify", activityIds: ["packet-flag"] },
    ]);
  });
});
