import { readFileSync } from "node:fs";
import { fileURLToPath } from "node:url";
import { describe, expect, it } from "vite-plus/test";

import { parseAssignmentContract } from "./assignment-contract.ts";

const source = readFileSync(
  fileURLToPath(
    new URL(
      "../../../../crates/ainigma-artifact-builder/contract/software_hardware_security.toml",
      import.meta.url,
    ),
  ),
  "utf8",
);
const week3Pages = [
  "task-1-buffer-overflows.mdx",
  "task-2-arbitrary-code-execution.mdx",
  "task-3-defeating-nx.mdx",
].map((page) =>
  readFileSync(
    fileURLToPath(
      new URL(`../../../../courses/software-hardware-security/week-03/${page}`, import.meta.url),
    ),
    "utf8",
  ),
);

describe("TOML assignment publication", () => {
  it("publishes all shellcoding targets and the Week 4 artifact with exact points", () => {
    const result = parseAssignmentContract(source);
    expect(result.ok).toBe(true);
    if (!result.ok) return;
    expect(result.value.courseDefinitionKey).toBe("software-hardware-security");
    expect(
      result.value.assignments.map(({ assignment_key, backend, points }) => ({
        assignment_key,
        backend,
        points,
      })),
    ).toEqual([
      {
        assignment_key: "shellcoding-lab3-task-1",
        backend: "instance",
        points: { numerator: 1, denominator: 1 },
      },
      {
        assignment_key: "shellcoding-lab3-task-2",
        backend: "instance",
        points: { numerator: 2, denominator: 1 },
      },
      {
        assignment_key: "shellcoding-lab3-task-3a",
        backend: "instance",
        points: { numerator: 1, denominator: 2 },
      },
      {
        assignment_key: "shellcoding-lab3-task-3b",
        backend: "instance",
        points: { numerator: 1, denominator: 2 },
      },
      {
        assignment_key: "week4-malware-task-1",
        backend: "artifact",
        points: { numerator: 1, denominator: 1 },
      },
    ]);
    for (const assignment of result.value.assignments) {
      expect(assignment.subparts).toEqual([
        {
          subpart_key: "answer",
          subpart_type: "learner_answer",
          weight: 1,
          is_required: true,
          grading_mode: "automatic",
          normalizer: "exact-v1",
          verifier_kind: "generated",
          max_answer_bytes: 128,
        },
      ]);
      expect(assignment.content_digest).toMatch(/^[0-9a-f]{64}$/);
    }
    expect(result.value.assignments[3]?.required_labels).toEqual({
      "isolation.profile": "setuid-exercise",
    });
  });

  it("keeps published Week 3 assignment keys aligned with the learner workspaces", () => {
    const result = parseAssignmentContract(source);
    expect(result.ok).toBe(true);
    if (!result.ok) return;
    const visibleKeys = week3Pages.flatMap((page) => {
      const inlineKeys = [
        ...page.matchAll(/<AssignmentWorkspace\b[^>]*\bassignmentKey="([^"]+)"/g),
      ].map((match) => match[1] ?? "");
      const metadataKey = page.match(/^\s*assignmentKey:\s*([a-z][a-z0-9_-]*)\s*$/m)?.[1];
      if (metadataKey) {
        expect(inlineKeys).toEqual([metadataKey]);
        return [metadataKey];
      }
      return inlineKeys;
    });
    expect(visibleKeys.sort((left, right) => left.localeCompare(right))).toEqual(
      result.value.assignments
        .filter((assignment) => assignment.group_key === "week-03")
        .map((assignment) => assignment.assignment_key)
        .sort((left, right) => left.localeCompare(right)),
    );
  });

  it("rejects missing, noncanonical, or ambiguous grading inputs", () => {
    expect(parseAssignmentContract(source.replace("points = 1\n", "")).ok).toBe(false);
    expect(parseAssignmentContract(source.replace('points = "1/2"', 'points = "2/4"')).ok).toBe(
      false,
    );
    expect(
      parseAssignmentContract(
        source.replace('id = "shellcoding-lab3-task-2"', 'id = "shellcoding-lab3-task-1"'),
      ).ok,
    ).toBe(false);
    expect(
      parseAssignmentContract(source.replace('backend = "artifact"', 'backend = "instance"')).ok,
    ).toBe(false);
    expect(
      parseAssignmentContract(
        source.replace(
          'stages = [{ id = "answer", flag = { kind = "pure_random" } }]',
          'stages = [{ id = "answer", required = false, flag = { kind = "pure_random" } }]',
        ),
      ).ok,
    ).toBe(false);
  });

  it("publishes zero-point static and read-only artifact assignments without flag stages", () => {
    const standalone = `schema_version = 2
course_definition_key = "test-course"
name = "Test course"
version = "1.0.0"
[[categories]]
number = 1
name = "Labs"
group_key = "labs"
[[categories.assignments]]
id = "static-note"
name = "Static note"
backend = "static"
points = 0
[[categories.assignments]]
id = "read-only-download"
name = "Download"
backend = "artifact"
points = 0
[categories.assignments.build]
directory = "assignments/download"
builder = { shell = {} }
[[categories.assignments.build.output]]
key = "starter"
kind = { resource = "starter.tar.gz" }
`;
    const result = parseAssignmentContract(standalone);
    expect(result.ok).toBe(true);
    if (!result.ok) return;
    expect(result.value.assignments).toMatchObject([
      { assignment_key: "static-note", backend: "static", subparts: [] },
      { assignment_key: "read-only-download", backend: "artifact", subparts: [] },
    ]);
    expect(
      parseAssignmentContract(
        standalone.replace(
          'id = "static-note"',
          'id = "static-note"\nstages = [{ id = "answer", flag = { kind = "pure_random" } }]',
        ),
      ).ok,
    ).toBe(false);
    expect(parseAssignmentContract(standalone.replace("points = 0", "points = 1")).ok).toBe(false);
    expect(
      parseAssignmentContract(
        standalone.replace('backend = "artifact"\npoints = 0', 'backend = "artifact"\npoints = 1'),
      ).ok,
    ).toBe(false);
  });

  it("rejects output metadata or build parameters that the worker cannot accept", () => {
    expect(
      parseAssignmentContract(source.replace('name = "overflow"', 'name = "../overflow"')).ok,
    ).toBe(false);
    expect(
      parseAssignmentContract(
        source.replace('media_type = "text/plain"', 'media_type = "text/plain; charset=utf-8"'),
      ).ok,
    ).toBe(false);
    expect(
      parseAssignmentContract(
        source.replace(
          'parameters = { TASK = "1", PART = "A" }',
          'parameters = { task = "1", PART = "A" }',
        ),
      ).ok,
    ).toBe(false);
    expect(
      parseAssignmentContract(
        source.replace('name = "reversable.bin"', 'name = "encrypted_output.txt"'),
      ).ok,
    ).toBe(false);
    const longName = "x".repeat(256);
    expect(
      parseAssignmentContract(
        source.replace(
          'kind = { resource = "reversable.bin" }\nname = "reversable.bin"',
          `kind = { resource = "${longName}" }`,
        ),
      ).ok,
    ).toBe(false);
  });
});
