import { describe, expect, it } from "vite-plus/test";
import {
  buildCourseRouteKey,
  parseCourseDefinitionKey,
  parseCourseOfferingKey,
} from "../learning/identifiers";
import {
  findCourseMembership,
  getCourseAccessState,
  parseCourseAccessRequests,
  parseCourseMemberships,
} from "./course-access";

const offeringKey = parseCourseOfferingKey("spring-2026");
const definitionKey = parseCourseDefinitionKey("security-fundamentals");
const courseRouteKey = buildCourseRouteKey(definitionKey, offeringKey);
const membershipResponse = {
  courses: [
    {
      offering_key: offeringKey,
      course_definition_key: "security-fundamentals",
      course_definition_release_id: "60000000-0000-0000-0000-000000000001",
    },
    {
      offering_key: "security-fundamentals-2026-autumn",
      course_definition_key: "security-fundamentals",
      course_definition_release_id: "60000000-0000-0000-0000-000000000002",
    },
  ],
};

describe("course access", () => {
  it("accepts only a matching course returned by the membership RPC", () => {
    const memberships = parseCourseMemberships(membershipResponse);

    expect(findCourseMembership(memberships, courseRouteKey)).toEqual({
      offeringKey,
      courseDefinitionKey: "security-fundamentals",
      courseDefinitionReleaseId: "60000000-0000-0000-0000-000000000001",
    });
    expect(
      findCourseMembership(
        memberships,
        buildCourseRouteKey(definitionKey, parseCourseOfferingKey("spring-2025")),
      ),
    ).toBeNull();
    expect(() => parseCourseMemberships({ courses: "invalid" })).toThrow();
  });

  it("accepts a rolling membership awaiting its first compiler release", () => {
    expect(
      parseCourseMemberships({
        courses: [
          {
            offering_key: offeringKey,
            course_definition_key: "security-fundamentals",
            course_definition_release_id: null,
          },
        ],
      }),
    ).toEqual([
      {
        offeringKey,
        courseDefinitionKey: "security-fundamentals",
        courseDefinitionReleaseId: null,
      },
    ]);
  });

  it("maps empty, pending, approved, and accepted records to UI access states", () => {
    expect(getCourseAccessState([], [], courseRouteKey)).toBe("empty");

    for (const status of ["pending", "approved"] as const) {
      const requests = parseCourseAccessRequests([
        { offering_key: offeringKey, course_definition_key: definitionKey, status },
      ]);
      expect(getCourseAccessState([], requests, courseRouteKey)).toBe("pending");
    }

    for (const status of ["rejected", "cancelled"] as const) {
      const requests = parseCourseAccessRequests([
        { offering_key: offeringKey, course_definition_key: definitionKey, status },
      ]);
      expect(getCourseAccessState([], requests, courseRouteKey)).toBe("empty");
    }

    expect(
      getCourseAccessState(parseCourseMemberships(membershipResponse), [], courseRouteKey),
    ).toBe("accepted");
  });

  it("does not reuse access from another definition with the same offering key", () => {
    const otherDefinition = parseCourseDefinitionKey("network-security");
    const otherRouteKey = buildCourseRouteKey(otherDefinition, offeringKey);
    const requests = parseCourseAccessRequests([
      { offering_key: offeringKey, course_definition_key: definitionKey, status: "pending" },
    ]);
    expect(getCourseAccessState([], requests, otherRouteKey)).toBe("empty");
    expect(
      findCourseMembership(parseCourseMemberships(membershipResponse), otherRouteKey),
    ).toBeNull();
  });
});
