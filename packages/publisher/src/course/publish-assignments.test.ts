import { readFileSync } from "node:fs";
import { fileURLToPath } from "node:url";
import { describe, expect, it } from "vite-plus/test";

import { runCliProgram } from "../cli-library.ts";
import { publishAssignmentsRequestSchema } from "../domain/publish-assignments.ts";
import { ok } from "../domain/result.ts";
import { program } from "../program.ts";
import { parseAssignmentContract } from "./assignment-contract.ts";
import { bootstrapAssignmentResultSchema } from "./bootstrap-assignment.ts";
import {
  publishAssignmentsParameters,
  publishAssignmentsStatement,
  runPublishAssignmentsCommand,
} from "./publish-assignments.ts";

const contractFile = fileURLToPath(
  new URL("../../../../courses/software-hardware-security/track.toml", import.meta.url),
);
const contract = parseAssignmentContract(readFileSync(contractFile, "utf8"));
if (!contract.ok) throw new Error(contract.error.message);
const request = publishAssignmentsRequestSchema.parse({
  contractFile,
  offeringKey: "autumn-2026",
  sourceCommit: "a".repeat(40),
  sourceDigest: "b".repeat(64),
  sourceArtifactRef: "artifact://software-hardware-security/source.tar.zst",
  expectedReleaseId: null,
  submissionDeadline: null,
});

describe("course publish-assignments", () => {
  it("parses the generic CLI command without an assignment-key switch", () => {
    const command = runCliProgram(
      program,
      [
        "course",
        "publish-assignments",
        "--contract",
        contractFile,
        "--offering",
        "autumn-2026",
        "--source-commit",
        "a".repeat(40),
        "--source-digest",
        "b".repeat(64),
        "--source-ref",
        "artifact://software-hardware-security/source.tar.zst",
      ],
      { out: () => undefined, err: () => undefined },
    );
    expect(command).toEqual({ kind: "course.publish-assignments", request });
  });

  it("sends one atomic release statement containing all generated verifier contracts", () => {
    expect(publishAssignmentsStatement).toContain("private.register_track_release");
    expect(publishAssignmentsStatement).toContain("private.publish_assignment_release");
    // The statement carries exactly what the parser derived from the contract.
    const parameters = publishAssignmentsParameters(request, contract.value);
    expect(parameters.slice(0, 5)).toEqual([
      contract.value.courseDefinitionKey,
      request.sourceCommit,
      request.sourceDigest,
      request.sourceArtifactRef,
      request.offeringKey,
    ]);
    expect(parameters[6]).toBeNull();
    expect(JSON.parse(parameters[5] as string)).toEqual(contract.value.assignments);
  });

  it("accepts an idempotent retry with zero newly inserted offering assignments", async () => {
    const out: string[] = [];
    const err: string[] = [];
    const status = await runPublishAssignmentsCommand(
      { kind: "course.publish-assignments", request },
      {
        io: { out: (value) => out.push(value), err: (value) => err.push(value) },
        environment: {},
        database: async (received, parsed) => {
          expect(received).toEqual(request);
          expect(parsed.assignments).toEqual(contract.value.assignments);
          return ok(
            bootstrapAssignmentResultSchema.parse({
              track_release_id: "60000000-0000-0000-0000-000000000001",
              published_assignment_count: 0,
            }),
          );
        },
      },
    );
    expect(status).toBe(0);
    expect(err).toEqual([]);
    expect(JSON.parse(out.join("") as string)).toMatchObject({
      assignment_count: contract.value.assignments.length,
      newly_published_assignment_count: 0,
    });
  });
});
