import { describe, expect, it } from "vite-plus/test";
import type { z } from "zod";

import {
  offeringCreateRequestSchema,
  type OfferingCreateRequest,
} from "../domain/offering-create.ts";
import {
  bootstrapParameters,
  bootstrapResultColumn,
  bootstrapStatement,
  describeBootstrapFailure,
} from "./bootstrap.ts";

/**
 * Fixtures cross the same schema as production input, so the schema is the only
 * source of the request shape and no assertion is needed to build one.
 */
type OfferingCreateInput = z.input<typeof offeringCreateRequestSchema>;

function request(overrides: Partial<OfferingCreateInput> = {}): OfferingCreateRequest {
  return offeringCreateRequestSchema.parse({
    offeringKey: "test-course-a-live",
    courseDefinitionKey: "test-course-a",
    code: "TEST-A-LIVE",
    ownerAuthUserId: "50000000-0000-0000-0000-000000000001",
    startsAt: null,
    endsAt: null,
    externalUrl: null,
    membershipVerification: "approval_only",
    status: "published",
    ...overrides,
  });
}

describe("offering bootstrap statement", () => {
  it("binds every placeholder exactly once", () => {
    const placeholders = new Set(bootstrapStatement.match(/\$\d+/gu) ?? []);
    expect([...placeholders].sort()).toEqual([
      "$1",
      "$2",
      "$3",
      "$4",
      "$5",
      "$6",
      "$7",
      "$8",
      "$9",
    ]);
  });

  it("calls only the live-content bootstrap and never the release-backed branch", () => {
    expect(bootstrapStatement).toContain("private.provision_live_course_offering");
    expect(bootstrapStatement).not.toContain("branch_course_offering");
  });

  it("aliases the result column the database boundary parses", () => {
    // Without the alias PostgreSQL names the column after the function, and every
    // bootstrap would read a missing column.
    expect(bootstrapStatement).toContain(`as ${bootstrapResultColumn}`);
  });

  it("orders parameters to match the placeholders", () => {
    expect(bootstrapParameters(request())).toEqual([
      "test-course-a-live",
      "test-course-a",
      "TEST-A-LIVE",
      "50000000-0000-0000-0000-000000000001",
      null,
      null,
      null,
      "approval_only",
      "published",
    ]);
  });

  it("passes optional window and link values through unchanged", () => {
    const parameters = bootstrapParameters(
      request({
        startsAt: "2026-09-01T00:00:00Z",
        endsAt: "2026-12-31T00:00:00Z",
        externalUrl: "https://example.test/course",
        membershipVerification: "external_membership",
        status: "draft",
      }),
    );
    expect(parameters.slice(4)).toEqual([
      "2026-09-01T00:00:00Z",
      "2026-12-31T00:00:00Z",
      "https://example.test/course",
      "external_membership",
      "draft",
    ]);
  });
});

describe("offering bootstrap failures", () => {
  it("explains that the owner has to sign in before owning an offering", () => {
    const failure = describeBootstrapFailure({ code: "P0002", message: "auth_user_not_found" });
    expect(failure.code).toBe("offering.owner.unknown");
    expect(failure.message).toContain("must sign in at least once");
  });

  it("names the missing prerequisite for an unadmitted definition", () => {
    expect(
      describeBootstrapFailure({ code: "PT404", message: "course_definition_not_found" }).code,
    ).toBe("offering.definition.unknown");
  });

  it("refuses to reassign an offering that already has an owner", () => {
    const failure = describeBootstrapFailure({
      code: "PT409",
      message: "course_offering_owner_conflict",
    });
    expect(failure.code).toBe("offering.owner.conflict");
    expect(failure.message).toContain("never reassigned silently");
  });

  it("separates an unreachable database from a rejected statement", () => {
    expect(describeBootstrapFailure({ message: "connect ECONNREFUSED" }).code).toBe(
      "offering.database.unreachable",
    );
    expect(describeBootstrapFailure({ code: "23514", message: "check_violation" })).toEqual({
      code: "offering.database.rejected",
      message: "23514: check_violation",
    });
  });

  it("reports the publisher boundary when the role cannot execute the RPC", () => {
    const failure = describeBootstrapFailure({ code: "42501", message: "permission denied" });
    expect(failure.code).toBe("offering.database.denied");
    expect(failure.message).toContain("ainigma_publisher");
  });
});
