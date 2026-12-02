import { readdirSync, readFileSync } from "node:fs";
import { join } from "node:path";
import { fileURLToPath } from "node:url";
import { describe, expect, it } from "vite-plus/test";

import { parseAssignmentContract } from "./assignment-contract.ts";

// The bundled track contract and its pages are inputs here, never expected
// values: tests do not copy what track.toml carries. Its parsed shape is
// recorded once, in the artifact builder's insta snapshot.
const trackDirectory = fileURLToPath(
  new URL("../../../../courses/software-hardware-security/", import.meta.url),
);
const bundledSource = readFileSync(join(trackDirectory, "track.toml"), "utf8");

// A synthetic contract owned by this file covers every publication rule.
const fixture = `schema_version = 2
track_key = "test-course"
name = "Test course"
version = "1.0.0"

[[categories]]
number = 1
name = "Labs"
group_key = "labs"

[[categories.assignments]]
id = "instance-lab"
name = "Instance lab"
backend = "instance"
points = "1/2"
required_labels = { "isolation.profile" = "setuid-exercise" }
stages = [{ id = "answer", flag = { kind = "pure_random" } }]
[categories.assignments.build]
directory = "instance-lab"
builder = { shell = { entrypoint = "build.sh" } }
parameters = { TASK = "1" }
[[categories.assignments.build.output]]
kind = { instance = "image-id.txt" }
[[categories.assignments.build.output]]
key = "program"
kind = { resource = "program" }
name = "program"

[[categories.assignments]]
id = "artifact-lab"
name = "Artifact lab"
backend = "artifact"
points = 1
stages = [
  { id = "reused", answer = { kind = "builder" }, allow_generated_answer_reuse = true },
  { id = "protected", answer = { kind = "builder" } },
]
[categories.assignments.build]
directory = "artifact-lab"
builder = { shell = { entrypoint = "build.sh" } }
[[categories.assignments.build.output]]
key = "binary"
kind = { resource = "binary.bin" }
name = "binary.bin"
[[categories.assignments.build.output]]
key = "notes"
kind = { resource = "notes.txt" }
name = "notes.txt"
media_type = "text/plain"
`;

function parsed(source: string) {
  const result = parseAssignmentContract(source);
  if (!result.ok) throw new Error(result.error.message);
  return result.value;
}

function coursePages(directory: string): string[] {
  return readdirSync(directory, { withFileTypes: true }).flatMap((entry) => {
    const path = join(directory, entry.name);
    if (entry.isDirectory()) return coursePages(path);
    return /\.mdx?$/.test(entry.name) ? [path] : [];
  });
}

describe("TOML assignment publication", () => {
  it("publishes exact points, labels and generated subparts with their reuse policy", () => {
    const contract = parsed(fixture);
    expect(contract.courseDefinitionKey).toBe("test-course");
    expect(contract.assignments).toMatchObject([
      {
        assignment_key: "instance-lab",
        assignment_version: "1.0.0",
        backend: "instance",
        group_key: "labs",
        points: { numerator: 1, denominator: 2 },
        required_labels: { "isolation.profile": "setuid-exercise" },
      },
      {
        assignment_key: "artifact-lab",
        backend: "artifact",
        points: { numerator: 1, denominator: 1 },
        required_labels: {},
      },
    ]);
    const generated = {
      subpart_type: "generated_answer",
      weight: 1,
      is_required: true,
      scoring_mode: "automatic",
      normalizer: "exact-v1",
      verifier_kind: "generated",
      max_answer_bytes: 128,
    };
    expect(contract.assignments.map((assignment) => assignment.subparts)).toEqual([
      [{ ...generated, subpart_key: "answer", allow_generated_answer_reuse: false }],
      [
        { ...generated, subpart_key: "reused", allow_generated_answer_reuse: true },
        { ...generated, subpart_key: "protected", allow_generated_answer_reuse: false },
      ],
    ]);
  });

  it("derives each content digest from its own assignment entry only", () => {
    const [instance, artifact] = parsed(fixture).assignments;
    expect(instance?.content_digest).toMatch(/^[0-9a-f]{64}$/);
    expect(artifact?.content_digest).toMatch(/^[0-9a-f]{64}$/);
    expect(instance?.content_digest).not.toBe(artifact?.content_digest);
    const [changedInstance, changedArtifact] = parsed(
      fixture.replace('directory = "artifact-lab"', 'directory = "artifact-lab-v2"'),
    ).assignments;
    expect(changedInstance?.content_digest).toBe(instance?.content_digest);
    expect(changedArtifact?.content_digest).not.toBe(artifact?.content_digest);
  });

  it("accepts the bundled track contract", () => {
    expect(parseAssignmentContract(bundledSource).ok).toBe(true);
  });

  it("keeps every course page workspace aligned with the published assignments", () => {
    const contract = parsed(bundledSource);
    const published = new Map(
      contract.assignments.map((assignment) => [assignment.assignment_key, assignment]),
    );
    const pagesByKey = new Map<string, string[]>();
    for (const path of coursePages(trackDirectory)) {
      const page = readFileSync(path, "utf8");
      const keys = new Set([
        ...[...page.matchAll(/^\s*-?\s*assignmentKey:\s*([a-z][a-z0-9_-]*)\s*$/gm)].map(
          (match) => match[1] ?? "",
        ),
        ...[...page.matchAll(/\bassignmentKey="([^"]+)"/g)].map((match) => match[1] ?? ""),
      ]);
      for (const key of keys) {
        expect(published.has(key), `${path} names unpublished assignment ${key}`).toBe(true);
        pagesByKey.set(key, [...(pagesByKey.get(key) ?? []), path]);
      }
      const subpartKeys = [...page.matchAll(/\bsubpartKey:\s*"([^"]+)"/g)].map((match) => match[1]);
      if (subpartKeys.length > 0) {
        expect(keys.size, `${path} lists subparts for exactly one assignment`).toBe(1);
        const [key] = keys;
        expect(subpartKeys, `${path} lists the graded subparts in order`).toEqual(
          published.get(key ?? "")?.subparts.map((part) => part.subpart_key),
        );
      }
    }
    for (const key of published.keys()) {
      expect(pagesByKey.get(key), `${key} has exactly one workspace page`).toHaveLength(1);
    }
  });

  it("rejects missing, noncanonical, or ambiguous grading inputs", () => {
    const invalid = [
      fixture.replace('points = "1/2"\n', ""),
      fixture.replace('points = "1/2"', 'points = "2/4"'),
      fixture.replace('id = "artifact-lab"', 'id = "instance-lab"'),
      fixture.replace('backend = "artifact"', 'backend = "instance"'),
      // A scored assignment needs at least one required stage.
      fixture.replace(
        '[{ id = "answer", flag = { kind = "pure_random" } }]',
        '[{ id = "answer", required = false, flag = { kind = "pure_random" } }]',
      ),
      fixture.replace(
        '{ id = "protected", answer = { kind = "builder" } }',
        '{ id = "protected", flag = { kind = "pure_random" }, answer = { kind = "builder" } }',
      ),
      fixture.replace(
        '[{ id = "answer", flag = { kind = "pure_random" } }]',
        '[{ id = "answer", flag = { kind = "pure_random" }, allow_generated_answer_reuse = true }]',
      ),
    ];
    for (const source of invalid) {
      expect(source).not.toBe(fixture);
      expect(parseAssignmentContract(source).ok).toBe(false);
    }
  });

  it("publishes zero-point static and read-only artifact assignments without flag stages", () => {
    const standalone = `schema_version = 2
track_key = "test-course"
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
    const invalid = [
      fixture.replace('name = "program"', 'name = "../program"'),
      fixture.replace('media_type = "text/plain"', 'media_type = "text/plain; charset=utf-8"'),
      fixture.replace('parameters = { TASK = "1" }', 'parameters = { task = "1" }'),
      fixture.replace('name = "binary.bin"', 'name = "notes.txt"'),
      fixture.replace(
        'kind = { resource = "binary.bin" }\nname = "binary.bin"',
        `kind = { resource = "${"x".repeat(256)}" }`,
      ),
    ];
    for (const source of invalid) {
      expect(source).not.toBe(fixture);
      expect(parseAssignmentContract(source).ok).toBe(false);
    }
  });
});
