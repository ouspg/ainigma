import { describe, expect, it } from "vite-plus/test";

import type {
  DependencyResolutionRoot,
  ProcessExecutor,
  ProcessInvocation,
} from "../domain/dependency-update.ts";
import {
  dependencyVersionSchema,
  packageNameSchema,
  projectPathSchema,
  resolutionRootIdSchema,
} from "../domain/dependency-update.ts";
import { cargoDependencyAdapter } from "./cargo.ts";

function cargoRoot(): DependencyResolutionRoot<"cargo"> {
  const path = projectPathSchema.parse(".");
  return {
    id: resolutionRootIdSchema.parse("cargo-workspace"),
    path,
    manager: "cargo",
    manifest: projectPathSchema.parse("Cargo.toml"),
    lockfile: projectPathSchema.parse("Cargo.lock"),
    projects: [{ path, manifest: projectPathSchema.parse("Cargo.toml") }],
  };
}

describe("Cargo candidate probe", () => {
  it("joins cargo-outdated records to configured Cargo workspace members", async () => {
    const resolutionRoot = cargoRoot();
    const inspection = await cargoDependencyAdapter("/repo").inspect(
      { resolutionRoot, packageNames: [] },
      {
        async run(invocation) {
          if (invocation.arguments[0] === "outdated") {
            return {
              kind: "process.completed",
              exitCode: 0,
              stdout: `${JSON.stringify({
                crate_name: "ainigma",
                dependencies: [
                  { name: "serde", project: "1.0.0", compat: "1.0.1", latest: "2.0.0" },
                ],
              })}\n`,
              stderr: "",
            };
          }
          return {
            kind: "process.completed",
            exitCode: 0,
            stdout: JSON.stringify({
              packages: [
                {
                  id: "ainigma 0.1.0",
                  name: "ainigma",
                  manifest_path: "/repo/Cargo.toml",
                  dependencies: [{ name: "serde" }],
                },
              ],
              workspace_members: ["ainigma 0.1.0"],
            }),
            stderr: "",
          };
        },
      },
    );
    expect(inspection.abnormalities).toEqual([]);
    expect(inspection.updates[0]).toMatchObject({
      packageName: "serde",
      current: "1.0.0",
      candidates: { kind: "compatible-and-major", compatible: "1.0.1", major: "2.0.0" },
    });
  });

  it("uses Cargo's lockfile dry run and preserves rejection diagnostics", async () => {
    const calls: ProcessInvocation[] = [];
    const executor: ProcessExecutor = {
      async run(invocation) {
        calls.push(invocation);
        return {
          kind: "process.completed",
          exitCode: 101,
          stdout: "",
          stderr: "candidate is outside the manifest requirement",
        };
      },
    };
    const resolutionRoot = cargoRoot();
    const project = resolutionRoot.projects[0];
    if (project === undefined) throw new Error("expected Cargo root project");
    const probe = await cargoDependencyAdapter("../..").probe(
      {
        resolutionRoot,
        project,
        packageName: packageNameSchema.parse("serde"),
        candidateVersion: dependencyVersionSchema.parse("2.0.0"),
      },
      executor,
    );
    expect(calls[0]).toEqual({
      executable: "cargo",
      arguments: ["update", "serde", "--precise", "2.0.0", "--dry-run"],
      cwd: ".",
      environment: { RUSTC_WRAPPER: "" },
    });
    expect(probe).toMatchObject({
      kind: "candidate.rejected",
      exitCode: 101,
      stderr: "candidate is outside the manifest requirement",
    });
  });

  it("applies selected majors separately from all compatible upgrades", async () => {
    const calls: ProcessInvocation[] = [];
    const executor: ProcessExecutor = {
      async run(invocation) {
        calls.push(invocation);
        return { kind: "process.completed", exitCode: 0, stdout: "", stderr: "" };
      },
    };
    const resolutionRoot = cargoRoot();
    const project = resolutionRoot.projects[0];
    if (project === undefined) throw new Error("expected Cargo root project");
    const dependency = (name: string) => ({
      project,
      resolutionRoot,
      packageName: packageNameSchema.parse(name),
      current: dependencyVersionSchema.parse("1.0.0"),
      candidates: { kind: "unknown" as const, reason: "test plan owns the exact target" },
    });
    const updates = [
      {
        dependency: dependency("serde"),
        target: { kind: "major" as const, version: dependencyVersionSchema.parse("2.0.0") },
      },
      {
        dependency: dependency("regex"),
        target: { kind: "major" as const, version: dependencyVersionSchema.parse("2.0.0") },
      },
      {
        dependency: dependency("tokio"),
        target: { kind: "compatible" as const, version: dependencyVersionSchema.parse("1.1.0") },
      },
    ];
    await expect(
      cargoDependencyAdapter("../..").apply({ resolutionRoot, updates }, executor),
    ).resolves.toEqual([]);
    expect(calls.map((call) => call.arguments)).toEqual([
      [
        "upgrade",
        "--compatible",
        "ignore",
        "--incompatible",
        "allow",
        "--package",
        "serde@2.0.0",
        "--package",
        "regex@2.0.0",
      ],
      ["upgrade", "--compatible", "allow", "--incompatible", "ignore", "--package", "tokio@1.1.0"],
    ]);
    const serde = updates[0];
    if (serde === undefined) throw new Error("expected serde update");
    await expect(
      cargoDependencyAdapter("../..").apply(
        {
          resolutionRoot,
          updates: [
            serde,
            {
              dependency: dependency("serde"),
              target: { kind: "major", version: dependencyVersionSchema.parse("3.0.0") },
            },
          ],
        },
        executor,
      ),
    ).resolves.toMatchObject([{ kind: "manager.capability.unavailable", capability: "update" }]);
    expect(calls).toHaveLength(2);
  });
});
