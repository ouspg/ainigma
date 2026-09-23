import { describe, expect, it } from "vite-plus/test";

import type { CliIo } from "../cli-library.ts";
import {
  bootstrapAssignmentRequestSchema,
  type BootstrapAssignmentRequest,
} from "../domain/bootstrap-assignment.ts";
import { err, ok, type Result } from "../domain/result.ts";
import {
  bootstrapAssignmentDatabaseUrl,
  bootstrapAssignmentParameters,
  bootstrapAssignmentResultSchema,
  type BootstrapAssignmentDatabase,
  type BootstrapAssignmentFailure,
  type BootstrapAssignmentOutcome,
} from "./bootstrap-assignment.ts";
import { bootstrapAssignmentReport, runBootstrapAssignmentCommand } from "./command.ts";

function recordingIo() {
  const out: string[] = [];
  const stderr: string[] = [];
  const io: CliIo = {
    out: (text) => out.push(text),
    err: (text) => stderr.push(text),
  };
  return { io, out: () => out.join(""), err: () => stderr.join("") };
}

const request: BootstrapAssignmentRequest = bootstrapAssignmentRequestSchema.parse({
  offeringKey: "test-course-a-live",
  courseDefinitionKey: "test-course-a",
  assignmentKey: "buffer-overflow",
  assignmentVersion: "1.0.0",
  groupKey: "bootstrap",
  submissionDeadline: "2099-01-01T00:00:00Z",
  sourceCommit: "1".repeat(40),
  sourceDigest: "2".repeat(64),
  sourceArtifactRef: "artifact://course/source.tar.zst",
  expectedReleaseId: null,
});

const command = { kind: "course.publish-bootstrap-assignment", request } as const;
const outcome: BootstrapAssignmentOutcome = bootstrapAssignmentResultSchema.parse({
  course_definition_release_id: "60000000-0000-0000-0000-000000000001",
  published_assignment_count: 1,
});

function databaseReturning(
  result: Result<BootstrapAssignmentOutcome, BootstrapAssignmentFailure>,
  seen: BootstrapAssignmentRequest[] = [],
): BootstrapAssignmentDatabase {
  return async (received) => {
    seen.push(received);
    return result;
  };
}

describe("bootstrap assignment command", () => {
  it("publishes through the narrow database boundary and reports durable identities", async () => {
    const captured = recordingIo();
    const seen: BootstrapAssignmentRequest[] = [];
    await expect(
      runBootstrapAssignmentCommand(command, {
        io: captured.io,
        environment: {},
        database: databaseReturning(ok(outcome), seen),
      }),
    ).resolves.toBe(0);
    expect(seen).toEqual([request]);
    expect(JSON.parse(captured.out())).toEqual(bootstrapAssignmentReport(outcome, command));
    expect(captured.err()).toContain("request_assignment_generation");
  });

  it("requires the dedicated publisher database URL", async () => {
    const captured = recordingIo();
    await expect(
      runBootstrapAssignmentCommand(command, {
        io: captured.io,
        environment: {},
        database: undefined,
      }),
    ).resolves.toBe(2);
    expect(captured.err()).toContain("AINIGMA_DATABASE_URL");
  });

  it("reports expected database failures without throwing", async () => {
    const captured = recordingIo();
    await expect(
      runBootstrapAssignmentCommand(command, {
        io: captured.io,
        environment: {},
        database: databaseReturning(
          err({
            code: "assignment.contract.conflict",
            message: "The immutable assignment differs.",
          }),
        ),
      }),
    ).resolves.toBe(1);
    expect(captured.err()).toContain("immutable assignment differs");
    expect(captured.out()).toBe("");
  });
});

describe("bootstrap assignment database configuration", () => {
  it("maps every validated request field to its SQL placeholder in order", () => {
    expect(bootstrapAssignmentParameters(request)).toEqual([
      "test-course-a-live",
      "test-course-a",
      "buffer-overflow",
      "1.0.0",
      "bootstrap",
      "2099-01-01T00:00:00Z",
      "1".repeat(40),
      "2".repeat(64),
      "artifact://course/source.tar.zst",
      null,
    ]);
  });

  it("shares the restricted publisher connection variable", () => {
    expect(
      bootstrapAssignmentDatabaseUrl({ AINIGMA_DATABASE_URL: "postgres://publisher" }),
    ).toEqual(ok("postgres://publisher"));
  });

  it("does not use an administrator database variable", () => {
    expect(bootstrapAssignmentDatabaseUrl({ DATABASE_URL: "postgres://admin" }).ok).toBe(false);
  });
});
