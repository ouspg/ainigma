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
  new URL(
    "../../../../crates/ainigma-artifact-builder/contract/software_hardware_security.toml",
    import.meta.url,
  ),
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
    expect(publishAssignmentsStatement).toContain("private.register_course_definition_release");
    expect(publishAssignmentsStatement).toContain("private.publish_assignment_release");
    const parameters = publishAssignmentsParameters(request, contract.value);
    expect(parameters.slice(0, 5)).toEqual([
      "software-hardware-security",
      "a".repeat(40),
      "b".repeat(64),
      "artifact://software-hardware-security/source.tar.zst",
      "autumn-2026",
    ]);
    expect(parameters[6]).toBeNull();
    const assignments = JSON.parse(parameters[5] as string) as Record<string, unknown>[];
    expect(assignments).toHaveLength(6);
    expect(assignments[0]).toMatchObject({
      assignment_key: "shellcoding-lab3-task-1",
      group_key: "week-03",
      points: { numerator: 1, denominator: 1 },
      subparts: [{ subpart_key: "answer", verifier_kind: "generated" }],
    });
    expect(assignments[4]).toMatchObject({
      assignment_key: "week4-malware-task-1",
      backend: "artifact",
    });
    const task2 = assignments[5];
    expect(task2).toMatchObject({
      assignment_key: "week4-malware-task-2",
      backend: "artifact",
    });
    if (!task2) throw new Error("Task 2 is missing from publication");
    expect((task2["subparts"] as Record<string, unknown>[])[0]).toMatchObject({
      subpart_key: "malicious_pdf",
      allow_generated_answer_reuse: true,
    });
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
          expect(parsed.assignments).toHaveLength(6);
          return ok(
            bootstrapAssignmentResultSchema.parse({
              course_definition_release_id: "60000000-0000-0000-0000-000000000001",
              published_assignment_count: 0,
            }),
          );
        },
      },
    );
    expect(status).toBe(0);
    expect(err).toEqual([]);
    expect(JSON.parse(out.join("") as string)).toMatchObject({
      assignment_count: 6,
      newly_published_assignment_count: 0,
    });
  });
});
