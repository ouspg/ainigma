import { readdirSync, readFileSync } from "node:fs";
import { join } from "node:path";
import { fileURLToPath } from "node:url";
import { describe, expect, it } from "vite-plus/test";

import { parseTaskContract } from "./task-contract.ts";

// The bundled track contract and its pages are inputs here, never expected
// values: tests do not copy what track.toml carries. Its parsed shape is
// recorded once, in the artifact builder's insta snapshot.
const trackDirectory = fileURLToPath(
  new URL("../../../../tracks/software-hardware-security/", import.meta.url),
);
const bundledSource = readFileSync(join(trackDirectory, "track.toml"), "utf8");

// A synthetic contract owned by this file covers every publication rule.
const fixture = `schema_version = 3
track_key = "test-course"
name = "Test track"
version = "1.0.0"

[[categories]]
number = 1
name = "Labs"
category_key = "labs"

[[categories.tasks]]
id = "instance-lab"
name = "Instance lab"
backend = "instance"
points = "1/2"
required_labels = { "isolation.profile" = "setuid-exercise" }
stages = [{ id = "answer", flag = { kind = "pure_random" } }]
[categories.tasks.build]
directory = "instance-lab"
builder = { shell = { entrypoint = "build.sh" } }
parameters = { TASK = "1" }
[[categories.tasks.build.output]]
kind = { instance = "image-id.txt" }
[[categories.tasks.build.output]]
key = "program"
kind = { resource = "program" }
name = "program"

[[categories.tasks]]
id = "artifact-lab"
name = "Artifact lab"
backend = "artifact"
points = 1
stages = [
  { id = "reused", answer = { kind = "builder" }, allow_generated_answer_reuse = true },
  { id = "protected", answer = { kind = "builder" } },
]
[categories.tasks.build]
directory = "artifact-lab"
builder = { shell = { entrypoint = "build.sh" } }
[[categories.tasks.build.output]]
key = "binary"
kind = { resource = "binary.bin" }
name = "binary.bin"
[[categories.tasks.build.output]]
key = "notes"
kind = { resource = "notes.txt" }
name = "notes.txt"
media_type = "text/plain"
`;

function parsed(source: string) {
  const result = parseTaskContract(source);
  if (!result.ok) throw new Error(result.error.message);
  return result.value;
}

function trackPages(directory: string): string[] {
  return readdirSync(directory, { withFileTypes: true }).flatMap((entry) => {
    const path = join(directory, entry.name);
    if (entry.isDirectory()) return trackPages(path);
    return /\.mdx?$/.test(entry.name) ? [path] : [];
  });
}

describe("TOML task publication", () => {
  it("pins only declared sandbox limits to the instance task version", () => {
    const withLimits = (limits: string, backend = "instance") =>
      fixture.replace(
        `backend = "${backend}"`,
        `backend = "${backend}"\nsandbox_limits = { ${limits} }`,
      );
    const original = parsed(fixture).tasks[0]!;
    const limited = parsed(withLimits("memory_mib = 256")).tasks[0]!;
    expect(original).not.toHaveProperty("sandbox_limits");
    expect(limited.sandbox_limits).toEqual({ memory_mib: 256 });
    expect(limited.content_digest).not.toBe(original.content_digest);
    for (const invalid of [
      "",
      "cpus = 0",
      "cpus = 1.0",
      "memory_mib = 63",
      "cpus = 17",
      "network = true",
    ])
      expect(parseTaskContract(withLimits(invalid)).ok).toBe(false);
    expect(parseTaskContract(withLimits("cpus = 1", "artifact")).ok).toBe(false);
  });

  it("binds the normalized instance service to the published content", () => {
    const withService = (declaration: string) =>
      parsed(fixture.replace('backend = "instance"', `backend = "instance"\n${declaration}`))
        .tasks[0]!;
    const tcp = withService("service = { port = 2222 }");
    expect(tcp.service).toEqual({ port: 2222, readiness: { type: "tcp" } });
    expect(tcp.content_digest).toBe(
      withService('service = { port = 2222, readiness = { type = "tcp" } }').content_digest,
    );
    const ssh = withService('service = { port = 2222, readiness = { type = "ssh" } }');
    expect(ssh.service?.readiness).toEqual({ type: "ssh" });
    expect(ssh.content_digest).not.toBe(tcp.content_digest);
    const http = withService(
      'service = { port = 8080, readiness = { type = "http", path = "/health/" } }',
    );
    expect(http.service?.readiness).toEqual({ type: "http", path: "/health/", status: 200 });
    expect(parsed(fixture).tasks[0]).not.toHaveProperty("service");
  });

  it.each([
    "port = 0",
    "port = 22.0",
    'port = 80, readiness = { type = "http", path = "/", status = 2e2 }',
    "port = 65536",
    'port = 80, host = "example.org"',
    'port = 22, readiness = { type = "ssh", user = "operator" }',
    'port = 80, readiness = { type = "http" }',
    'port = 80, readiness = { type = "http", path = "//elsewhere" }',
    'port = 80, readiness = { type = "http", path = "/a/../b" }',
    'port = 80, readiness = { type = "http", path = "/path?query" }',
    'port = 80, readiness = { type = "http", path = "/", status = 302 }',
  ])("rejects invalid service settings %s", (service) => {
    const source = fixture.replace(
      'backend = "instance"',
      `backend = "instance"\nservice = { ${service} }`,
    );
    expect(parseTaskContract(source).ok).toBe(false);
  });

  it("rejects services on non-instance tasks", () => {
    const source = fixture.replace(
      'backend = "artifact"',
      'backend = "artifact"\nservice = { port = 80 }',
    );
    expect(parseTaskContract(source).ok).toBe(false);
  });

  it("publishes exact points, labels and generated stages with their reuse policy", () => {
    const contract = parsed(fixture);
    expect(contract.trackKey).toBe("test-course");
    expect(contract.tasks).toMatchObject([
      {
        task_key: "instance-lab",
        task_version: "1.0.0",
        backend: "instance",
        category_key: "labs",
        points: { numerator: 1, denominator: 2 },
        required_labels: { "isolation.profile": "setuid-exercise" },
      },
      {
        task_key: "artifact-lab",
        backend: "artifact",
        points: { numerator: 1, denominator: 1 },
        required_labels: {},
      },
    ]);
    const generated = {
      stage_type: "generated_answer",
      weight: 1,
      is_required: true,
      scoring_mode: "automatic",
      normalizer: "exact-v1",
      verifier_kind: "generated",
      max_answer_bytes: 128,
    };
    expect(contract.tasks.map((task) => task.stages)).toEqual([
      [{ ...generated, stage_key: "answer", allow_generated_answer_reuse: false }],
      [
        { ...generated, stage_key: "reused", allow_generated_answer_reuse: true },
        { ...generated, stage_key: "protected", allow_generated_answer_reuse: false },
      ],
    ]);
  });

  it("derives each content digest from its own task entry only", () => {
    const [instance, artifact] = parsed(fixture).tasks;
    expect(instance?.content_digest).toMatch(/^[0-9a-f]{64}$/);
    expect(artifact?.content_digest).toMatch(/^[0-9a-f]{64}$/);
    expect(instance?.content_digest).not.toBe(artifact?.content_digest);
    const [changedInstance, changedArtifact] = parsed(
      fixture.replace('directory = "artifact-lab"', 'directory = "artifact-lab-v2"'),
    ).tasks;
    expect(changedInstance?.content_digest).toBe(instance?.content_digest);
    expect(changedArtifact?.content_digest).not.toBe(artifact?.content_digest);
  });

  it("accepts the bundled track contract", () => {
    expect(parseTaskContract(bundledSource).ok).toBe(true);
  });

  it("keeps every track page workspace aligned with the published tasks", () => {
    const contract = parsed(bundledSource);
    const published = new Map(contract.tasks.map((task) => [task.task_key, task]));
    const pagesByKey = new Map<string, string[]>();
    for (const path of trackPages(trackDirectory)) {
      const page = readFileSync(path, "utf8");
      const keys = new Set([
        ...[...page.matchAll(/^\s*-?\s*taskKey:\s*([a-z][a-z0-9_-]*)\s*$/gm)].map(
          (match) => match[1] ?? "",
        ),
        ...[...page.matchAll(/\btaskKey="([^"]+)"/g)].map((match) => match[1] ?? ""),
      ]);
      for (const key of keys) {
        expect(published.has(key), `${path} names unpublished task ${key}`).toBe(true);
        pagesByKey.set(key, [...(pagesByKey.get(key) ?? []), path]);
      }
      const stageKeys = [...page.matchAll(/\bstageKey:\s*"([^"]+)"/g)].map((match) => match[1]);
      if (stageKeys.length > 0) {
        expect(keys.size, `${path} lists stages for exactly one task`).toBe(1);
        const [key] = keys;
        expect(stageKeys, `${path} lists the graded stages in order`).toEqual(
          published.get(key ?? "")?.stages.map((part) => part.stage_key),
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
      // A scored task needs at least one required stage.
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
      expect(parseTaskContract(source).ok).toBe(false);
    }
  });

  it("publishes zero-point static and read-only artifact tasks without flag stages", () => {
    const standalone = `schema_version = 3
track_key = "test-course"
name = "Test track"
version = "1.0.0"
[[categories]]
number = 1
name = "Labs"
category_key = "labs"
[[categories.tasks]]
id = "static-note"
name = "Static note"
backend = "static"
points = 0
[[categories.tasks]]
id = "read-only-download"
name = "Download"
backend = "artifact"
points = 0
[categories.tasks.build]
directory = "tasks/download"
builder = { shell = {} }
[[categories.tasks.build.output]]
key = "starter"
kind = { resource = "starter.tar.gz" }
`;
    const result = parseTaskContract(standalone);
    expect(result.ok).toBe(true);
    if (!result.ok) return;
    expect(result.value.tasks).toMatchObject([
      { task_key: "static-note", backend: "static", stages: [] },
      { task_key: "read-only-download", backend: "artifact", stages: [] },
    ]);
    expect(
      parseTaskContract(
        standalone.replace(
          'id = "static-note"',
          'id = "static-note"\nstages = [{ id = "answer", flag = { kind = "pure_random" } }]',
        ),
      ).ok,
    ).toBe(false);
    expect(parseTaskContract(standalone.replace("points = 0", "points = 1")).ok).toBe(false);
    expect(
      parseTaskContract(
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
      expect(parseTaskContract(source).ok).toBe(false);
    }
  });
});
