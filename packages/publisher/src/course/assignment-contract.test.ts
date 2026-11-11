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
const localSeed = readFileSync(
  fileURLToPath(
    new URL("../../../../supabase/course-seeds/software-hardware-security.sql", import.meta.url),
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
  it("publishes the shellcoding targets and both Week 4 artifacts with exact points", () => {
    const result = parseAssignmentContract(source);
    expect(result.ok).toBe(true);
    if (!result.ok) return;
    expect(result.value.courseDefinitionKey).toBe("software-hardware-security");
    expect(result.value.assignments.map(({ assignment_version }) => assignment_version)).toEqual([
      "1.0.1",
      "1.0.1",
      "1.0.1",
      "1.0.1",
      "1.0.2",
      "1.0.2",
    ]);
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
      {
        assignment_key: "week4-malware-task-2",
        backend: "artifact",
        points: { numerator: 1, denominator: 1 },
      },
    ]);
    for (const assignment of result.value.assignments.slice(0, 5)) {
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
          allow_generated_answer_reuse: false,
        },
      ]);
      expect(assignment.content_digest).toMatch(/^[0-9a-f]{64}$/);
    }
    const task2 = result.value.assignments[5];
    expect(task2?.subparts.map((part) => part.subpart_key)).toEqual([
      "malicious_pdf",
      "pdf_auto_execution_key",
      "pdf_action_type",
      "pdf_decoded_message",
      "pdf_javascript_method",
      "pdf_target",
      "malicious_doc",
      "macro_entrypoint",
      "interpreter",
      "powershell_option",
      "written_filename",
      "executed_program",
    ]);
    expect(
      task2?.subparts
        .filter((part) => !part.allow_generated_answer_reuse)
        .map((part) => part.subpart_key),
    ).toEqual(["pdf_decoded_message"]);
    expect(task2?.content_digest).toMatch(/^[0-9a-f]{64}$/);
    expect(result.value.assignments[3]?.required_labels).toEqual({
      "isolation.profile": "setuid-exercise",
    });
  });

  it("keeps every Week 4 document question aligned with its graded subpart", () => {
    const result = parseAssignmentContract(source);
    expect(result.ok).toBe(true);
    if (!result.ok) return;
    const worksheet = readFileSync(
      new URL(
        "../../../../courses/software-hardware-security/week-04/task-2-malicious-documents.mdx",
        import.meta.url,
      ),
      "utf8",
    );
    expect([...worksheet.matchAll(/subpartKey: "([^"]+)"/g)].map((match) => match[1])).toEqual(
      result.value.assignments
        .find((assignment) => assignment.assignment_key === "week4-malware-task-2")
        ?.subparts.map((part) => part.subpart_key),
    );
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

  it("keeps the local database seed aligned with parser-derived versions and digests", () => {
    const result = parseAssignmentContract(source);
    expect(result.ok).toBe(true);
    if (!result.ok) return;
    for (const assignment of result.value.assignments) {
      const marker = `'assignment_key', '${assignment.assignment_key}',`;
      const start = localSeed.lastIndexOf(marker);
      expect(start).toBeGreaterThanOrEqual(0);
      const next = localSeed.indexOf("\n    jsonb_build_object(", start + marker.length);
      const block = localSeed.slice(start, next < 0 ? undefined : next);
      expect(block).toContain(`'assignment_version', '${assignment.assignment_version}'`);
      expect(block).toContain(`'content_digest', '${assignment.content_digest}'`);
    }
  });

  it("keeps the published Week 3 contracts unchanged while the new release contains only Week 4", () => {
    const result = parseAssignmentContract(source);
    expect(result.ok).toBe(true);
    if (!result.ok) return;
    expect(
      result.value.assignments
        .slice(0, 4)
        .map(({ assignment_version, content_digest }) => [assignment_version, content_digest]),
    ).toEqual([
      ["1.0.1", "fc3b9a3119cfe620987dd0fe2610be00e6bf4bc26f25f7e71fdeef93d4fb1160"],
      ["1.0.1", "4be5f9ef384b628b49313d4b5bfd9b413c92c9f3cb9cf538d33ef42e1aa13a84"],
      ["1.0.1", "c71d7dd93946a817ca330bef44fd7fc3891818a291ebb7a36dbf7f1e401ade0e"],
      ["1.0.1", "ff526f7b8360af1246bc2c5ad7103aecccc2c4206fbcf68a9e505e395bfdcdf7"],
    ]);
    const week4Publication = localSeed.slice(localSeed.indexOf("-- Publish only Week 4"));
    expect(week4Publication).not.toContain("shellcoding-lab3-task-");
    expect(week4Publication).toContain("'60000000-0000-0000-0000-000000000004'");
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
          'stages = [{ id = "answer", answer = { kind = "builder" } }]',
          'stages = [{ id = "answer", required = false, answer = { kind = "builder" } }]',
        ),
      ).ok,
    ).toBe(false);
    expect(
      parseAssignmentContract(
        source.replace(
          'stages = [{ id = "answer", answer = { kind = "builder" } }]',
          'stages = [{ id = "answer", flag = { kind = "pure_random" }, answer = { kind = "builder" } }]',
        ),
      ).ok,
    ).toBe(false);
    expect(
      parseAssignmentContract(
        source.replace(
          'stages = [{ id = "answer", answer = { kind = "builder" } }]',
          'stages = [{ id = "answer", flag = { kind = "pure_random" }, allow_generated_answer_reuse = true }]',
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
