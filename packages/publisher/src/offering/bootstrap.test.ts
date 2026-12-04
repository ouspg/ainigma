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
  githubConfigurationParameters,
  githubConfigurationStatement,
} from "./bootstrap.ts";

/**
 * Fixtures cross the same schema as production input, so the schema is the only
 * source of the request shape and no assertion is needed to build one.
 */
type OfferingCreateInput = z.input<typeof offeringCreateRequestSchema>;

function request(overrides: Partial<OfferingCreateInput> = {}): OfferingCreateRequest {
  return offeringCreateRequestSchema.parse({
    offeringKey: "test-course-a-live",
    trackKey: "test-course-a",
    code: "TEST-A-LIVE",
    ownerAuthUserId: "50000000-0000-0000-0000-000000000001",
    startsAt: null,
    endsAt: null,
    externalUrl: null,
    membershipVerification: "approval_only",
    status: "published",
    githubTrackConfiguration: null,
    ...overrides,
  });
}

describe("offering bootstrap statement", () => {
  it("accepts an offering key separate from the track key", () => {
    expect(
      request({
        offeringKey: "autumn-2026",
        trackKey: "software-hardware-security",
      }).offeringKey,
    ).toBe("autumn-2026");
  });

  it("binds every placeholder exactly once", () => {
    const placeholders = new Set(bootstrapStatement.match(/\$\d+/gu) ?? []);
    expect(
      [...placeholders].sort((left, right) => Number(left.slice(1)) - Number(right.slice(1))),
    ).toEqual(["$1", "$2", "$3", "$4", "$5", "$6", "$7", "$8", "$9"]);
  });

  it("binds the GitHub adapter configuration separately using neutral identifiers", () => {
    expect(githubConfigurationStatement).toContain("private.configure_github_track");
    expect(githubConfigurationStatement).toContain("p_external_group_id");
    expect(githubConfigurationStatement).toContain("p_repository_template_name");
    expect(new Set(githubConfigurationStatement.match(/\$\d+/gu) ?? [])).toEqual(
      new Set(["$1", "$2", "$3", "$4", "$5", "$6"]),
    );
  });

  it("calls only the rolling bootstrap and never the release-backed branch", () => {
    expect(bootstrapStatement).toContain("private.provision_teaching_offering");
    expect(bootstrapStatement).not.toContain("branch_offering");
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
        externalUrl: "https://example.test/track",
        membershipVerification: "external_membership",
        status: "draft",
      }),
    );
    expect(parameters.slice(4)).toEqual([
      "2026-09-01T00:00:00Z",
      "2026-12-31T00:00:00Z",
      "https://example.test/track",
      "external_membership",
      "draft",
    ]);
  });

  it("passes one complete GitHub track configuration", () => {
    const configured = request({
      githubTrackConfiguration: {
        externalGroupId: "320458245",
        externalGroupHandle: "ainigma-test",
        repositoryTemplateOwner: "ouspg",
        repositoryTemplateName: "SoftwareHardwareSec-template",
        invitationEmailDomain: "nicce.dev",
      },
    });
    expect(
      githubConfigurationParameters(configured.trackKey, configured.githubTrackConfiguration!),
    ).toEqual([
      "test-course-a",
      "320458245",
      "ainigma-test",
      "ouspg",
      "SoftwareHardwareSec-template",
      "nicce.dev",
    ]);
  });
});

describe("offering bootstrap failures", () => {
  it("explains that the owner has to sign in before owning an offering", () => {
    const failure = describeBootstrapFailure({ code: "P0002", message: "auth_user_not_found" });
    expect(failure.code).toBe("offering.owner.unknown");
    expect(failure.message).toContain("must sign in at least once");
  });

  it("names the missing prerequisite for an unregistered track", () => {
    expect(describeBootstrapFailure({ code: "PT404", message: "track_not_found" }).code).toBe(
      "offering.track.unknown",
    );
  });

  it("refuses to change the membership verification of an existing offering", () => {
    expect(
      describeBootstrapFailure({
        code: "PT409",
        message: "offering_membership_verification_conflict",
      }).code,
    ).toBe("offering.membership_verification.conflict");
  });

  it("refuses to reassign an offering that already has an owner", () => {
    const failure = describeBootstrapFailure({
      code: "PT409",
      message: "offering_owner_conflict",
    });
    expect(failure.code).toBe("offering.owner.conflict");
    expect(failure.message).toContain("never reassigned silently");
  });

  it("explains that offering creation cannot retarget an external provider", () => {
    const failure = describeBootstrapFailure({
      code: "PT409",
      message: "track_external_configuration_conflict",
    });
    expect(failure.code).toBe("offering.external.configuration_conflict");
    expect(failure.message).toContain("never retargets");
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
