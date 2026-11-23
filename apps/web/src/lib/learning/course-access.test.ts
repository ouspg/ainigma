import { describe, expect, it, vi } from "vite-plus/test";
import type { SupabaseClient } from "@supabase/supabase-js";
import type { Database } from "@ainigma/supabase-types/public";
import {
  buildCourseRouteKey,
  parseCourseDefinitionKey,
  parseCourseOfferingKey,
  parseCourseDefinitionReleaseId,
} from "./identifiers";
import { loadCourseAccessState, loadCourseMembership } from "./course-access";

const offeringKey = parseCourseOfferingKey("spring-2026");
const definitionKey = parseCourseDefinitionKey("security-fundamentals");
const courseRouteKey = buildCourseRouteKey(definitionKey, offeringKey);
const membership = {
  offeringKey,
  courseDefinitionKey: definitionKey,
  courseDefinitionReleaseId: parseCourseDefinitionReleaseId("60000000-0000-0000-0000-000000000001"),
};
const row = {
  offering_key: offeringKey,
  course_definition_key: definitionKey,
  course_definition_release_id: membership.courseDefinitionReleaseId,
};

function client(data: unknown) {
  const rpc = vi.fn().mockResolvedValue({ data, error: null });
  return { rpc, supabase: { rpc } as unknown as SupabaseClient<Database> };
}

describe("course access", () => {
  it("loads only the requested membership and verifies its returned identity", async () => {
    const { rpc, supabase } = client([row]);
    await expect(loadCourseMembership(supabase, courseRouteKey)).resolves.toEqual(membership);
    expect(rpc).toHaveBeenCalledWith("get_my_course_membership", {
      p_course_route_key: courseRouteKey,
    });
    await expect(loadCourseMembership(client([]).supabase, courseRouteKey)).resolves.toBeNull();
  });

  it("rejects malformed, ambiguous, or mismatched membership projections", async () => {
    for (const data of [
      "invalid",
      [row, row],
      [{ ...row, course_definition_key: "network-security" }],
      [{ ...row, course_definition_release_id: "invalid" }],
    ]) {
      await expect(loadCourseMembership(client(data).supabase, courseRouteKey)).rejects.toThrow();
    }
  });

  it("accepts a rolling membership awaiting its first compiler release", async () => {
    await expect(
      loadCourseMembership(
        client([{ ...row, course_definition_release_id: null }]).supabase,
        courseRouteKey,
      ),
    ).resolves.toEqual({ ...membership, courseDefinitionReleaseId: null });
  });

  it("takes the access state from the database for the requested course only", async () => {
    for (const state of [
      "requestable",
      "enrollment_closed",
      "pending",
      "awaiting_external_access",
      "active",
      "suspended",
      "revoked",
    ] as const) {
      const { rpc, supabase } = client(state);
      await expect(loadCourseAccessState(supabase, courseRouteKey)).resolves.toBe(state);
      expect(rpc).toHaveBeenCalledWith("get_my_course_access_state", {
        p_course_route_key: courseRouteKey,
      });
    }
  });

  it("rejects an access state the web does not know", async () => {
    for (const data of ["accepted", "anonymous", null, ["active"]]) {
      await expect(loadCourseAccessState(client(data).supabase, courseRouteKey)).rejects.toThrow();
    }
  });
});
