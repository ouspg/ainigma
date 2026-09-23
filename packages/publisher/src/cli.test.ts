import { describe, expect, it } from "vite-plus/test";

import { fileURLToPath } from "node:url";

import { courseDefinitionReleaseIdSchema } from "./domain/bootstrap-assignment.ts";
import type { ProcessInvocation } from "./domain/dependency-update.ts";
import { courseOfferingIdSchema } from "./domain/course-identifiers.ts";
import { ok } from "./domain/result.ts";
import { run, type CliIo, type CliRuntime } from "./cli.ts";

function recordingIo() {
  const out: string[] = [];
  const err: string[] = [];
  const io: CliIo = {
    out: (text) => out.push(text),
    err: (text) => err.push(text),
  };
  return { io, out: () => out.join(""), err: () => err.join("") };
}

const testRepositoryRoot = new URL("../../../", import.meta.url);
const cargoWorkspaceMetadata = JSON.stringify({
  packages: [
    {
      id: "ainigma 0.1.0",
      manifest_path: fileURLToPath(new URL("crates/ainigma/Cargo.toml", testRepositoryRoot)),
    },
    {
      id: "ainigma-external-access-worker 0.1.0",
      manifest_path: fileURLToPath(
        new URL("crates/ainigma-external-access-worker/Cargo.toml", testRepositoryRoot),
      ),
    },
  ],
  workspace_members: ["ainigma 0.1.0", "ainigma-external-access-worker 0.1.0"],
});

function withCargoMetadata(runtime: CliRuntime): CliRuntime {
  return {
    ...runtime,
    executor: {
      async run(invocation) {
        if (invocation.executable === "cargo" && invocation.arguments[0] === "metadata") {
          return {
            kind: "process.completed",
            exitCode: 0,
            stdout: cargoWorkspaceMetadata,
            stderr: "",
          };
        }
        return runtime.executor.run(invocation);
      },
    },
  };
}

function isNpmCommand(invocation: ProcessInvocation, name: string): boolean {
  return invocation.executable === "npm" && invocation.arguments[0] === name;
}

const emptyNpmRuntime: CliRuntime = withCargoMetadata({
  executor: {
    async run() {
      return { kind: "process.completed", exitCode: 0, stdout: "{}", stderr: "" };
    },
  },
});

describe("ainigma CLI", () => {
  it("generates top-level help from the command definitions", async () => {
    const captured = recordingIo();
    await expect(run(["--help"], captured.io)).resolves.toBe(0);
    expect(captured.out()).toContain("Course compiler and developer/operator CLI.");
    expect(captured.out()).toContain("course");
    expect(captured.out()).toContain("deps");
    expect(captured.out()).toContain("inspect");
    expect(captured.err()).toBe("");
  });

  it("generates check help, including its declared options", async () => {
    const captured = recordingIo();
    await expect(run(["course", "check", "--help"], captured.io)).resolves.toBe(0);
    expect(captured.out()).toContain("--file PATH");
    expect(captured.out()).toContain("--stdin");
    expect(captured.out()).toContain("--json");
    expect(captured.out()).toContain("--pretty");
    expect(captured.out()).toContain("--color MODE");
    expect(captured.err()).toBe("");
  });

  it("keeps offering archival as an argument-free compiler placeholder", async () => {
    const captured = recordingIo();
    await expect(run(["offering", "archive"], captured.io)).resolves.toBe(1);
    expect(captured.err()).toContain("ainigma offering archive: not implemented yet");
    expect(captured.out()).toBe("");
  });

  it("parses and dispatches the temporary remote-instance assignment publication command", async () => {
    const captured = recordingIo();
    const seen: string[] = [];
    await expect(
      run(
        [
          "course",
          "publish-bootstrap-assignment",
          "--offering",
          "test-course-a-live",
          "--definition",
          "test-course-a",
          "--assignment",
          "buffer-overflow",
          "--deadline",
          "2099-01-01T00:00:00Z",
          "--source-commit",
          "1".repeat(40),
          "--source-digest",
          "2".repeat(64),
          "--source-ref",
          "artifact://course/source.tar.zst",
        ],
        captured.io,
        {
          ...emptyNpmRuntime,
          assignmentDatabase: async (request) => {
            seen.push(
              `${request.assignmentKey}:${request.assignmentVersion}:${request.groupKey}:${request.expectedReleaseId ?? "none"}`,
            );
            return ok({
              course_definition_release_id: courseDefinitionReleaseIdSchema.parse(
                "60000000-0000-0000-0000-000000000001",
              ),
              published_assignment_count: 1,
            });
          },
        },
      ),
    ).resolves.toBe(0);
    expect(seen).toEqual(["buffer-overflow:1.0.0:bootstrap:none"]);
    expect(JSON.parse(captured.out())).toMatchObject({
      offering_key: "test-course-a-live",
      assignment_key: "buffer-overflow",
      assignment_version: "1.0.0",
      required_worker_capability: "bootstrap-instance",
    });
  });

  it("prints the package version", async () => {
    const captured = recordingIo();
    await expect(run(["--version"], captured.io)).resolves.toBe(0);
    expect(captured.out()).toMatch(/^\d+\.\d+\.\d+\n$/);
    expect(captured.err()).toBe("");
  });

  for (const [argv, expected] of [
    [[], "No matching option or command found."],
    [["nonsense"], "Unexpected option or subcommand: `nonsense`."],
    [["course"], "No matching option or command found."],
    [["course", "check"], "No matching option found."],
    [["deps"], "No matching command found."],
    [["course", "check", "--stdin", "--stdin"], "cannot be used multiple times"],
  ] as const) {
    it(`renders Optique's generated usage error for ${argv.join(" ") || "no arguments"}`, async () => {
      const captured = recordingIo();
      await expect(run(argv, captured.io)).resolves.toBe(2);
      expect(captured.err()).toContain("Usage: ainigma");
      expect(captured.err()).toContain(expected);
      expect(captured.out()).toBe("");
    });
  }

  it("decodes a valid command before dispatching it", async () => {
    const captured = recordingIo();
    await expect(
      run(["course", "check", "--stdin", "--json", "--pretty"], captured.io),
    ).resolves.toBe(1);
    expect(captured.err()).toContain("ainigma course check (stdin): not implemented yet");
    expect(captured.out()).toBe("");
  });

  it("rejects selectors that do not exist in the dependency inventory", async () => {
    const captured = recordingIo();
    await expect(
      run(["deps", "check", "--project", "missing/project"], captured.io, emptyNpmRuntime),
    ).resolves.toBe(2);
    expect(captured.err()).toContain("No configured dependency project or manager matches");
  });

  it("rejects an invalid environment log level", async () => {
    const previous = process.env["AINIGMA_LOG_LEVEL"];
    process.env["AINIGMA_LOG_LEVEL"] = "verbose";
    try {
      const captured = recordingIo();
      await expect(run(["course", "build"], captured.io)).resolves.toBe(2);
      expect(captured.err()).toContain("Invalid AINIGMA_LOG_LEVEL: verbose");
    } finally {
      if (previous === undefined) delete process.env["AINIGMA_LOG_LEVEL"];
      else process.env["AINIGMA_LOG_LEVEL"] = previous;
    }
  });

  it("reports unsupported definitions without repeating the configured inventory", async () => {
    const captured = recordingIo();
    await expect(run(["deps", "check"], captured.io, emptyNpmRuntime)).resolves.toBe(1);
    expect(captured.out()).not.toContain("Resolution root:");
    expect(captured.out()).not.toContain("Project:");
    expect(captured.err()).toContain("Untracked dependency definition:");
  });

  it("keeps selected configured members in the JSON inventory", async () => {
    const captured = recordingIo();
    await expect(
      run(["deps", "check", "--project", "apps/web", "--json"], captured.io, emptyNpmRuntime),
    ).resolves.toBe(0);
    const report: {
      readonly version: number;
      readonly resolutionRoots: readonly {
        readonly projects: readonly { readonly path: string }[];
      }[];
    } = JSON.parse(captured.out());
    expect(report.resolutionRoots).toHaveLength(1);
    expect(report.resolutionRoots[0]?.projects.map((project) => project.path)).toEqual([
      "apps/web",
    ]);
    expect(report.version).toBe(1);
    expect(report).not.toHaveProperty("inventory");
  });

  it("reports concurrent major-version probe progress before the final report", async () => {
    const captured = recordingIo();
    const runtime: CliRuntime = withCargoMetadata({
      executor: {
        async run(invocation) {
          if (isNpmCommand(invocation, "outdated")) {
            return {
              kind: "process.completed",
              exitCode: 1,
              stdout: JSON.stringify({
                astro: {
                  current: "5.0.0",
                  wanted: "5.0.0",
                  latest: "6.0.0",
                  dependent: "web",
                },
              }),
              stderr: "",
            };
          }
          return { kind: "process.completed", exitCode: 0, stdout: "{}", stderr: "" };
        },
      },
    });

    await expect(
      run(["deps", "check", "--manager", "npm", "--probe-major"], captured.io, runtime),
    ).resolves.toBe(0);
    expect(captured.err()).toContain("Major-version probes: started 1/1");
    expect(captured.err()).toContain("Major-version probes: completed 1/1");
    expect(captured.err()).toContain("estimated sequential time");
    expect(captured.out()).toContain("apps/web: astro 5.0.0 -> 5.0.0");
    expect(captured.out()).toContain("Probe apps/web: astro@6.0.0: resolvable");
  });

  it("reports unimplemented non-dependency commands after successful parsing", async () => {
    for (const argv of [["course", "build"], ["inspect"]]) {
      const captured = recordingIo();
      await expect(run(argv, captured.io)).resolves.toBe(1);
      expect(captured.err()).toContain("not implemented yet");
      expect(captured.out()).toBe("");
    }
  });

  it("updates the whole npm workspace through the injected process boundary", async () => {
    const captured = recordingIo();
    const calls: string[][] = [];
    let inspected = false;
    const runtime: CliRuntime = withCargoMetadata({
      executor: {
        async run(invocation) {
          calls.push([...invocation.arguments]);
          const firstInspection = isNpmCommand(invocation, "outdated") && !inspected;
          if (isNpmCommand(invocation, "outdated")) inspected = true;
          return {
            kind: "process.completed",
            exitCode: 0,
            stdout: firstInspection
              ? JSON.stringify({
                  "@supabase/supabase-js": {
                    current: "5.0.0",
                    wanted: "5.1.0",
                    latest: "5.1.0",
                    dependent: "ainigma-monorepo",
                  },
                })
              : isNpmCommand(invocation, "outdated")
                ? "{}"
                : "",
            stderr: "",
          };
        },
      },
    });
    await expect(run(["deps", "update", "--manager", "npm"], captured.io, runtime)).resolves.toBe(
      0,
    );
    expect(calls).toEqual([
      ["outdated", "--json", "--workspaces", "--include-workspace-root"],
      ["install", "@supabase/supabase-js@5.1.0", "--workspaces=false"],
      ["outdated", "--json", "--workspaces", "--include-workspace-root"],
    ]);
  });

  it("keeps interactive approval scoped to one project when package names repeat", async () => {
    const captured = recordingIo();
    const calls: string[][] = [];
    const confirmations: string[] = [];
    let inspectionCount = 0;
    const runtime: CliRuntime = withCargoMetadata({
      executor: {
        async run(invocation) {
          calls.push([...invocation.arguments]);
          if (!isNpmCommand(invocation, "outdated")) {
            return { kind: "process.completed", exitCode: 0, stdout: "", stderr: "" };
          }
          inspectionCount += 1;
          return {
            kind: "process.completed",
            exitCode: 1,
            stdout: JSON.stringify({
              typescript:
                inspectionCount === 1
                  ? [
                      { current: "6.0.0", wanted: "6.1.0", latest: "7.0.0", dependent: "web" },
                      { current: "6.0.0", wanted: "6.1.0", latest: "7.0.0", dependent: "docs" },
                    ]
                  : { current: "6.1.0", wanted: "6.1.0", latest: "7.0.0", dependent: "web" },
            }),
            stderr: "",
          };
        },
      },
      async confirmMajorUpdate({ dependency }) {
        confirmations.push(dependency.project.path);
        return dependency.project.path === "docs";
      },
    });
    await expect(
      run(["deps", "update", "--manager", "npm", "--major"], captured.io, runtime),
    ).resolves.toBe(0);
    expect(confirmations).toEqual(["apps/web", "docs"]);
    expect(calls).toContainEqual(["install", "typescript@7.0.0", "--workspace", "docs"]);
    expect(calls).toContainEqual(["install", "typescript@6.1.0", "--workspace", "apps/web"]);
    expect(calls).not.toContainEqual(["install", "typescript@6.1.0", "--workspace", "docs"]);
  });

  it("updates compatible versions without prompting for majors by default", async () => {
    const captured = recordingIo();
    const calls: string[][] = [];
    let confirmationCount = 0;
    let inspectionCount = 0;
    const outdated = JSON.stringify({
      astro: { current: "5.0.0", wanted: "5.1.0", latest: "5.1.0", dependent: "web" },
      typescript: { current: "6.0.0", wanted: "6.0.0", latest: "7.0.0", dependent: "web" },
    });
    const runtime: CliRuntime = withCargoMetadata({
      executor: {
        async run(invocation) {
          calls.push([...invocation.arguments]);
          if (isNpmCommand(invocation, "outdated")) inspectionCount += 1;
          return {
            kind: "process.completed",
            exitCode: isNpmCommand(invocation, "outdated") ? 1 : 0,
            stdout: !isNpmCommand(invocation, "outdated")
              ? ""
              : inspectionCount === 1
                ? outdated
                : JSON.stringify({
                    typescript: {
                      current: "6.0.0",
                      wanted: "6.0.0",
                      latest: "7.0.0",
                      dependent: "web",
                    },
                  }),
            stderr: "",
          };
        },
      },
      async confirmMajorUpdate() {
        confirmationCount += 1;
        return true;
      },
    });
    await expect(run(["deps", "update", "--manager", "npm"], captured.io, runtime)).resolves.toBe(
      0,
    );
    expect(confirmationCount).toBe(0);
    expect(calls).toContainEqual(["install", "astro@5.1.0", "--workspace", "apps/web"]);
    expect(calls.some((call) => call.includes("typescript@7.0.0"))).toBe(false);
    expect(captured.out()).toContain("Major update not applied apps/web: typescript");
  });

  it("queries and updates only explicitly selected major packages", async () => {
    const captured = recordingIo();
    const calls: { executable: string; arguments: readonly string[] }[] = [];
    let npmInspectionCount = 0;
    const runtime: CliRuntime = withCargoMetadata({
      executor: {
        async run(invocation) {
          calls.push({ executable: invocation.executable, arguments: invocation.arguments });
          if (invocation.arguments[0] === "metadata") {
            return {
              kind: "process.completed",
              exitCode: 0,
              stdout: JSON.stringify({ packages: [], workspace_members: [] }),
              stderr: "",
            };
          }
          if (isNpmCommand(invocation, "outdated")) {
            npmInspectionCount += 1;
            return {
              kind: "process.completed",
              exitCode: 1,
              stdout: JSON.stringify(
                npmInspectionCount === 1
                  ? {
                      "@astrojs/mdx": {
                        current: "7.0.8",
                        wanted: "7.0.8",
                        latest: "8.0.1",
                        dependent: "web",
                      },
                      typescript: {
                        current: "6.0.0",
                        wanted: "6.1.0",
                        latest: "7.0.0",
                        dependent: "web",
                      },
                    }
                  : {},
              ),
              stderr: "",
            };
          }
          return { kind: "process.completed", exitCode: 0, stdout: "", stderr: "" };
        },
      },
    });
    await expect(
      run(["deps", "update", "--major", "--package", "@astrojs/mdx"], captured.io, runtime),
    ).resolves.toBe(0);
    expect(calls).toContainEqual({
      executable: "npm",
      arguments: ["outdated", "@astrojs/mdx", "--json", "--workspaces", "--include-workspace-root"],
    });
    expect(calls).toContainEqual({
      executable: "npm",
      arguments: ["install", "@astrojs/mdx@8.0.1", "--workspace", "apps/web"],
    });
    expect(calls.some((call) => call.arguments.includes("typescript@6.1.0"))).toBe(false);
    expect(calls.some((call) => call.arguments[0] === "upgrade")).toBe(false);
    expect(captured.out()).not.toContain("Resolution root: . (cargo)");
    expect(captured.out()).not.toContain("supabase/functions");
  });

  it("updates related selected packages in one npm transaction", async () => {
    const captured = recordingIo();
    const calls: { executable: string; arguments: readonly string[] }[] = [];
    let npmInspectionCount = 0;
    const runtime: CliRuntime = withCargoMetadata({
      executor: {
        async run(invocation) {
          calls.push({ executable: invocation.executable, arguments: invocation.arguments });
          if (invocation.arguments[0] === "metadata") {
            return {
              kind: "process.completed",
              exitCode: 0,
              stdout: JSON.stringify({ packages: [], workspace_members: [] }),
              stderr: "",
            };
          }
          if (isNpmCommand(invocation, "outdated")) {
            npmInspectionCount += 1;
            return {
              kind: "process.completed",
              exitCode: npmInspectionCount === 1 ? 1 : 0,
              stdout:
                npmInspectionCount === 1
                  ? JSON.stringify({
                      "@astryxdesign/core": [
                        {
                          current: "0.5.4",
                          wanted: "0.5.4",
                          latest: "0.6.0",
                          dependent: "@astryxdesign/theme-neutral",
                        },
                        {
                          current: "0.5.4",
                          wanted: "0.5.4",
                          latest: "0.6.0",
                          dependent: "web",
                        },
                      ],
                      "@astryxdesign/theme-neutral": {
                        current: "0.5.4",
                        wanted: "0.5.4",
                        latest: "0.6.0",
                        dependent: "web",
                      },
                    })
                  : "{}",
              stderr: "",
            };
          }
          return { kind: "process.completed", exitCode: 0, stdout: "", stderr: "" };
        },
      },
    });
    await expect(
      run(
        [
          "deps",
          "update",
          "--major",
          "--package",
          "@astryxdesign/core",
          "--package",
          "@astryxdesign/theme-neutral",
        ],
        captured.io,
        runtime,
      ),
    ).resolves.toBe(0);
    expect(calls).toContainEqual({
      executable: "npm",
      arguments: [
        "install",
        "@astryxdesign/core@0.6.0",
        "@astryxdesign/theme-neutral@0.6.0",
        "--workspace",
        "apps/web",
      ],
    });
    expect(calls.filter((call) => call.arguments[0] === "install")).toHaveLength(1);
  });

  it("keeps update JSON normalized instead of nesting resolution roots per update", async () => {
    const captured = recordingIo();
    await expect(
      run(["deps", "update", "--manager", "npm", "--json"], captured.io, emptyNpmRuntime),
    ).resolves.toBe(0);
    const report: { readonly version: number; readonly runs: readonly unknown[] } = JSON.parse(
      captured.out(),
    );
    expect(report.version).toBe(1);
    expect(report.runs).toHaveLength(1);
    expect(captured.out()).not.toContain('"request":{"resolutionRoot"');
  });

  it("generates offering create help, including its declared options", async () => {
    const captured = recordingIo();
    await expect(run(["offering", "create", "--help"], captured.io)).resolves.toBe(0);
    for (const option of [
      "--offering",
      "--definition",
      "--code",
      "--owner",
      "--status",
      "--verification",
      "--starts-at",
      "--ends-at",
      "--external-url",
      "--github-organization-id",
      "--github-organization",
      "--github-template-owner",
      "--github-template-repository",
      "--github-email-domain",
    ])
      expect(captured.out()).toContain(option);
  });

  it("rejects an offering key that the database constraint would reject", async () => {
    const captured = recordingIo();
    await expect(
      run(
        [
          "offering",
          "create",
          "--offering",
          "Security_2026",
          "--definition",
          "test-course-a",
          "--code",
          "SEC",
          "--owner",
          "50000000-0000-0000-0000-000000000001",
        ],
        captured.io,
      ),
    ).resolves.toBe(2);
    expect(captured.err()).toContain("Usage: ainigma");
    expect(captured.out()).toBe("");
  });

  it("dispatches a parsed offering create through the injected publisher boundary", async () => {
    const captured = recordingIo();
    const seen: string[] = [];
    await expect(
      run(
        [
          "offering",
          "create",
          "--offering",
          "test-course-a-live",
          "--definition",
          "test-course-a",
          "--code",
          "TEST-A-LIVE",
          "--owner",
          "50000000-0000-0000-0000-000000000001",
        ],
        captured.io,
        {
          ...emptyNpmRuntime,
          database: async (request) => {
            seen.push(`${request.offeringKey}:${request.status}:${request.membershipVerification}`);
            return ok({
              courseId: courseOfferingIdSchema.parse("70000000-0000-0000-0000-000000000001"),
            });
          },
        },
      ),
    ).resolves.toBe(0);
    expect(seen).toEqual(["test-course-a-live:published:approval_only"]);
    const report: { readonly course_id: string } = JSON.parse(captured.out());
    expect(report.course_id).toBe("70000000-0000-0000-0000-000000000001");
  });

  it("passes a complete GitHub configuration with offering creation", async () => {
    const captured = recordingIo();
    const seen: unknown[] = [];
    await expect(
      run(
        [
          "offering",
          "create",
          "--offering",
          "software-hardware-security-autumn-2026",
          "--definition",
          "software-hardware-security",
          "--code",
          "IC00AJ74",
          "--owner",
          "50000000-0000-0000-0000-000000000001",
          "--verification",
          "external_membership",
          "--github-organization-id",
          "320458245",
          "--github-organization",
          "ainigma-test",
          "--github-template-owner",
          "ouspg",
          "--github-template-repository",
          "SoftwareHardwareSec-template",
          "--github-email-domain",
          "NICCE.DEV",
        ],
        captured.io,
        {
          ...emptyNpmRuntime,
          database: async (request) => {
            seen.push(request.githubCourseDefinitionConfiguration);
            return ok({
              courseId: courseOfferingIdSchema.parse("70000000-0000-0000-0000-000000000001"),
            });
          },
        },
      ),
    ).resolves.toBe(0);
    expect(seen).toEqual([
      {
        externalGroupId: "320458245",
        externalGroupHandle: "ainigma-test",
        repositoryTemplateOwner: "ouspg",
        repositoryTemplateName: "SoftwareHardwareSec-template",
        invitationEmailDomain: "nicce.dev",
      },
    ]);
  });

  it("rejects a partial GitHub configuration before reaching the database", async () => {
    const captured = recordingIo();
    await expect(
      run(
        [
          "offering",
          "create",
          "--offering",
          "software-hardware-security-autumn-2026",
          "--definition",
          "software-hardware-security",
          "--code",
          "IC00AJ74",
          "--owner",
          "50000000-0000-0000-0000-000000000001",
          "--github-organization",
          "ainigma-test",
        ],
        captured.io,
      ),
    ).resolves.toBe(2);
    expect(captured.err()).toContain("--github-organization-id");
  });

  it("reports an inverted offering window as a usage error without touching the database", async () => {
    const captured = recordingIo();
    await expect(
      run(
        [
          "offering",
          "create",
          "--offering",
          "test-course-a-live",
          "--definition",
          "test-course-a",
          "--code",
          "TEST-A-LIVE",
          "--owner",
          "50000000-0000-0000-0000-000000000001",
          "--starts-at",
          "2026-12-31T00:00:00Z",
          "--ends-at",
          "2026-09-01T00:00:00Z",
        ],
        captured.io,
      ),
    ).resolves.toBe(2);
    expect(captured.err()).toContain("--ends-at must be later than --starts-at");
    expect(captured.out()).toBe("");
  });

  it("requires a publisher connection for offering create in production", async () => {
    const captured = recordingIo();
    const previous = process.env["AINIGMA_DATABASE_URL"];
    delete process.env["AINIGMA_DATABASE_URL"];
    try {
      await expect(
        run(
          [
            "offering",
            "create",
            "--offering",
            "test-course-a-live",
            "--definition",
            "test-course-a",
            "--code",
            "TEST-A-LIVE",
            "--owner",
            "50000000-0000-0000-0000-000000000001",
          ],
          captured.io,
        ),
      ).resolves.toBe(2);
      expect(captured.err()).toContain("AINIGMA_DATABASE_URL");
    } finally {
      if (previous === undefined) delete process.env["AINIGMA_DATABASE_URL"];
      else process.env["AINIGMA_DATABASE_URL"] = previous;
    }
  });
});
