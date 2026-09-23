import { describe, expect, it } from "vite-plus/test";

import type { CliIo } from "../cli-library.ts";
import { courseOfferingIdSchema } from "../domain/course-identifiers.ts";
import {
  offeringCreateRequestSchema,
  type OfferingCreateRequest,
} from "../domain/offering-create.ts";
import { err, ok, type Result } from "../domain/result.ts";
import type { OfferingBootstrapFailure, OfferingBootstrapOutcome } from "./bootstrap.ts";
import { offeringBootstrapReport, runOfferingCommand } from "./command.ts";
import {
  offeringDatabaseUrl,
  postgresOfferingDatabase,
  type OfferingDatabase,
} from "./database.ts";

function recordingIo() {
  const out: string[] = [];
  const err: string[] = [];
  const io: CliIo = {
    out: (text) => out.push(text),
    err: (text) => err.push(text),
  };
  return { io, out: () => out.join(""), err: () => err.join("") };
}

const request: OfferingCreateRequest = offeringCreateRequestSchema.parse({
  offeringKey: "test-course-a-live",
  courseDefinitionKey: "test-course-a",
  code: "TEST-A-LIVE",
  ownerAuthUserId: "50000000-0000-0000-0000-000000000001",
  startsAt: null,
  endsAt: null,
  externalUrl: null,
  membershipVerification: "approval_only",
  status: "published",
  githubCourseDefinitionConfiguration: null,
});

const accepted = { kind: "offering.create", request } as const;

const courseId = courseOfferingIdSchema.parse("70000000-0000-0000-0000-000000000001");

function databaseReturning(
  outcome: Result<OfferingBootstrapOutcome, OfferingBootstrapFailure>,
  seen: OfferingCreateRequest[] = [],
): OfferingDatabase {
  return async (received) => {
    seen.push(received);
    return outcome;
  };
}

function failure(code: OfferingBootstrapFailure["code"]): OfferingBootstrapFailure {
  return { code, message: `${code} happened` };
}

describe("offering create command", () => {
  it("passes the validated request to the publisher boundary", async () => {
    const captured = recordingIo();
    const seen: OfferingCreateRequest[] = [];
    await expect(
      runOfferingCommand(accepted, {
        io: captured.io,
        environment: {},
        database: databaseReturning(ok({ courseId }), seen),
      }),
    ).resolves.toBe(0);
    expect(seen).toEqual([request]);
  });

  it("echoes the resolved offering without making a claim about its current release", async () => {
    const captured = recordingIo();
    await runOfferingCommand(accepted, {
      io: captured.io,
      environment: {},
      database: databaseReturning(ok({ courseId })),
    });
    const report: Record<string, unknown> = JSON.parse(captured.out());
    expect(report).toEqual({
      offering_key: "test-course-a-live",
      course_definition_key: "test-course-a",
      course_id: courseId,
    });
  });

  it("keeps stdout parseable and points at the enrollment follow-up on stderr", async () => {
    const captured = recordingIo();
    await runOfferingCommand(accepted, {
      io: captured.io,
      environment: {},
      database: databaseReturning(ok({ courseId })),
    });
    expect(captured.out()).not.toContain("approval_required");
    expect(captured.err()).toContain("approval_required");
    expect(captured.err()).toContain(
      "ainigma-course-admin mode set --definition test-course-a --offering test-course-a-live",
    );
  });

  it("reports a rejected request without reaching the database", async () => {
    const captured = recordingIo();
    let called = false;
    await expect(
      runOfferingCommand(
        {
          kind: "offering.create.invalid",
          offeringKey: request.offeringKey,
          failure: { code: "offering.time_window.invalid", message: "--ends-at too early" },
        },
        {
          io: captured.io,
          environment: {},
          database: async () => {
            called = true;
            return ok({ courseId });
          },
        },
      ),
    ).resolves.toBe(2);
    expect(called).toBe(false);
    expect(captured.err()).toContain("--ends-at too early");
    expect(captured.out()).toBe("");
  });

  it("requires a publisher connection when no boundary is injected", async () => {
    const captured = recordingIo();
    await expect(
      runOfferingCommand(accepted, { io: captured.io, environment: {}, database: undefined }),
    ).resolves.toBe(2);
    expect(captured.err()).toContain("AINIGMA_DATABASE_URL");
  });

  it("maps an unknown owner to a failure exit code and an actionable message", async () => {
    const captured = recordingIo();
    await expect(
      runOfferingCommand(accepted, {
        io: captured.io,
        environment: {},
        database: databaseReturning(err(failure("offering.owner.unknown"))),
      }),
    ).resolves.toBe(1);
    expect(captured.err()).toContain("offering.owner.unknown happened");
    expect(captured.out()).toBe("");
  });
});

describe("offering database configuration", () => {
  it("uses the dedicated publisher URL", () => {
    expect(offeringDatabaseUrl({ AINIGMA_DATABASE_URL: "postgres://a" })).toEqual(
      ok("postgres://a"),
    );
  });

  it("does not fall back to an ambient generic database credential", () => {
    expect(offeringDatabaseUrl({ DATABASE_URL: "postgres://admin" }).ok).toBe(false);
  });

  it("returns a value rather than throwing when the environment is unset", () => {
    const result = offeringDatabaseUrl({});
    expect(result.ok).toBe(false);
    expect(result.ok ? "" : result.error.code).toBe("offering.database.not_configured");
  });

  it("rejects a blank URL", () => {
    expect(offeringDatabaseUrl({ AINIGMA_DATABASE_URL: "   " }).ok).toBe(false);
  });

  it("rejects a non-PostgreSQL URL", () => {
    expect(offeringDatabaseUrl({ AINIGMA_DATABASE_URL: "https://example.test" }).ok).toBe(false);
  });

  it("configures the definition and creates the offering in one transaction", async () => {
    const statements: string[] = [];
    const configuredRequest = offeringCreateRequestSchema.parse({
      ...request,
      githubCourseDefinitionConfiguration: {
        externalGroupId: "320458245",
        externalGroupHandle: "ainigma-test",
        repositoryTemplateOwner: "ouspg",
        repositoryTemplateName: "SoftwareHardwareSec-template",
        invitationEmailDomain: "nicce.dev",
      },
    });
    const database = postgresOfferingDatabase("postgres://publisher", () => ({
      async connect() {},
      async query<Row>(statement: string) {
        statements.push(statement);
        const rows = statement.includes("provision_live_course_offering")
          ? [{ course_id: courseId }]
          : [];
        return { rows: rows as Row[] };
      },
      async end() {},
    }));

    await expect(database(configuredRequest)).resolves.toEqual(ok({ courseId }));
    expect(statements).toHaveLength(4);
    expect(statements[0]).toBe("begin");
    expect(statements[1]).toContain("configure_github_course_definition");
    expect(statements[2]).toContain("provision_live_course_offering");
    expect(statements[3]).toBe("commit");
  });

  it("rolls back without creating an offering when definition configuration fails", async () => {
    const statements: string[] = [];
    const configuredRequest = offeringCreateRequestSchema.parse({
      ...request,
      githubCourseDefinitionConfiguration: {
        externalGroupId: "320458245",
        externalGroupHandle: "ainigma-test",
        repositoryTemplateOwner: "ouspg",
        repositoryTemplateName: "SoftwareHardwareSec-template",
        invitationEmailDomain: null,
      },
    });
    const database = postgresOfferingDatabase("postgres://publisher", () => ({
      async connect() {},
      async query<Row>(statement: string) {
        statements.push(statement);
        if (statement.includes("configure_github_course_definition")) {
          throw {
            code: "PT409",
            message: "course_definition_external_configuration_conflict",
          };
        }
        return { rows: [] as Row[] };
      },
      async end() {},
    }));

    const outcome = await database(configuredRequest);
    expect(outcome.ok).toBe(false);
    expect(outcome.ok ? "" : outcome.error.code).toBe("offering.external.configuration_conflict");
    expect(statements).toHaveLength(3);
    expect(statements[0]).toBe("begin");
    expect(statements[1]).toContain("configure_github_course_definition");
    expect(statements[2]).toBe("rollback");
  });
});

describe("offering bootstrap report", () => {
  it("carries the branded course id through to the report", () => {
    expect(offeringBootstrapReport({ courseId }, accepted)).toEqual({
      offering_key: "test-course-a-live",
      course_definition_key: "test-course-a",
      course_id: courseId,
    });
  });
});
