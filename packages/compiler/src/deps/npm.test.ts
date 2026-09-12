import { describe, expect, it } from "vite-plus/test";

import type {
  DependencyResolutionRoot,
  ProcessExecutor,
  ProcessInvocation,
} from "../domain/dependency-update.ts";
import { projectPathSchema } from "../domain/dependency-update.ts";
import { npmDependencyAdapter } from "./npm.ts";
import { runDependencyUpdate } from "./update.ts";

function root(): DependencyResolutionRoot {
  const path = projectPathSchema.parse(".");
  return {
    id: "npm-workspace",
    path,
    manager: "npm",
    manifest: projectPathSchema.parse("package.json"),
    lockfile: projectPathSchema.parse("package-lock.json"),
    projects: [{ path, manager: "npm", manifest: projectPathSchema.parse("package.json") }],
  };
}

function rootWithWebWorkspace(): DependencyResolutionRoot {
  const resolutionRoot = root();
  return {
    ...resolutionRoot,
    projects: [
      ...resolutionRoot.projects,
      {
        path: projectPathSchema.parse("apps/web"),
        manager: "npm",
        manifest: projectPathSchema.parse("apps/web/package.json"),
      },
    ],
  };
}

function executor(outputs: readonly string[]): {
  readonly executor: ProcessExecutor;
  readonly calls: ProcessInvocation[];
} {
  const calls: ProcessInvocation[] = [];
  let index = 0;
  return {
    calls,
    executor: {
      async run(invocation) {
        calls.push(invocation);
        return {
          kind: "process.completed",
          exitCode:
            invocation.executable === "npm" && invocation.arguments[0] === "outdated" ? 1 : 0,
          stdout: outputs[index++] ?? "{}",
          stderr: "",
        };
      },
    },
  };
}

describe("npm dependency adapter", () => {
  it("normalizes wanted and latest without treating npm exit 1 as a failure", async () => {
    const run = executor([
      JSON.stringify({
        astro: {
          current: "5.0.0",
          wanted: "5.1.0",
          latest: "6.0.0",
          dependent: "ainigma-monorepo",
        },
      }),
    ]);
    const inspection = await npmDependencyAdapter("../..").inspect(
      { resolutionRoot: root(), packageNames: [] },
      run.executor,
    );
    expect(run.calls[0]).toEqual({
      executable: "npm",
      arguments: ["outdated", "--json", "--workspaces", "--include-workspace-root"],
      cwd: ".",
    });
    expect(inspection.abnormalities).toEqual([]);
    expect(inspection.updates[0]).toMatchObject({
      packageName: "astro",
      classification: "compatible",
      versions: { current: "5.0.0", wanted: "5.1.0", latest: "6.0.0" },
    });
  });

  it("re-inspects after the whole-workspace compatible update", async () => {
    const outdated = JSON.stringify({
      astro: { current: "5.0.0", wanted: "5.1.0", latest: "5.1.0", dependent: "ainigma-monorepo" },
    });
    const run = executor([outdated, "", "{}"]);
    const resolutionRoot = root();
    const result = await runDependencyUpdate(
      npmDependencyAdapter("../.."),
      resolutionRoot,
      { includeCompatible: true, approvedMajorUpdates: [] },
      [],
      run.executor,
    );
    expect(result.abnormalities).toEqual([]);
    expect(run.calls.map((call) => call.arguments)).toEqual([
      ["outdated", "--json", "--workspaces", "--include-workspace-root"],
      ["install", "astro@5.1.0", "--workspaces=false"],
      ["outdated", "--json", "--workspaces", "--include-workspace-root"],
    ]);
  });

  it("normalizes npm's per-workspace arrays for one package", async () => {
    const run = executor([
      JSON.stringify({
        typescript: [
          { current: "5.0.0", wanted: "5.1.0", latest: "5.1.0", dependent: "ainigma-monorepo" },
        ],
      }),
    ]);
    const inspection = await npmDependencyAdapter("../..").inspect(
      { resolutionRoot: root(), packageNames: [] },
      run.executor,
    );
    expect(inspection.abnormalities).toEqual([]);
    expect(inspection.updates).toHaveLength(1);
    expect(inspection.updates[0]?.packageName).toBe("typescript");
  });

  it("attributes npm's workspace-directory dependent names", async () => {
    const run = executor([
      JSON.stringify({
        "@astrojs/mdx": {
          current: "4.0.0",
          wanted: "4.0.1",
          latest: "4.0.1",
          dependent: "web",
        },
      }),
    ]);
    const inspection = await npmDependencyAdapter("../..").inspect(
      { resolutionRoot: rootWithWebWorkspace(), packageNames: [] },
      run.executor,
    );
    expect(inspection.abnormalities).toEqual([]);
    expect(inspection.updates[0]?.project.path).toBe("apps/web");
  });

  it("probes an exact npm candidate in its owning workspace", async () => {
    const resolutionRoot = rootWithWebWorkspace();
    const project = resolutionRoot.projects.find((candidate) => candidate.path === "apps/web");
    if (project === undefined) throw new Error("expected web workspace");
    const run = executor(["{}"]);
    const probe = await npmDependencyAdapter("../..").probe(
      {
        resolutionRoot,
        project,
        packageName: "typescript",
        candidateVersion: "7.0.2",
      },
      run.executor,
    );
    expect(probe.kind).toBe("candidate.resolvable");
    expect(run.calls[0]?.arguments).toEqual([
      "install",
      "typescript@7.0.2",
      "--workspace",
      "apps/web",
      "--dry-run",
      "--strict-peer-deps",
      "--ignore-scripts",
      "--json",
    ]);
  });

  it("preserves npm's structured resolution diagnostic without parsing its detail", async () => {
    const resolutionRoot = rootWithWebWorkspace();
    const project = resolutionRoot.projects.find((candidate) => candidate.path === "apps/web");
    if (project === undefined) throw new Error("expected web workspace");
    const probe = await npmDependencyAdapter("../..").probe(
      {
        resolutionRoot,
        project,
        packageName: "@astryxdesign/theme-neutral",
        candidateVersion: "0.6.0",
      },
      {
        async run() {
          return {
            kind: "process.completed",
            exitCode: 1,
            stdout: JSON.stringify({
              error: {
                code: "ERESOLVE",
                summary: "unable to resolve dependency tree",
                detail: "The manager-provided explanation.",
              },
            }),
            stderr: "npm error code ERESOLVE",
          };
        },
      },
    );
    expect(probe).toMatchObject({
      kind: "candidate.rejected",
      diagnostic: {
        kind: "manager",
        code: "ERESOLVE",
        summary: "unable to resolve dependency tree",
        detail: "The manager-provided explanation.",
      },
    });
  });

  it("installs related updates for one workspace in a single npm transaction", async () => {
    const resolutionRoot = rootWithWebWorkspace();
    const project = resolutionRoot.projects[1];
    if (project === undefined) throw new Error("expected web workspace");
    const run = executor([""]);
    const adapter = npmDependencyAdapter("../..");
    const update = (packageName: string) => ({
      project,
      resolutionRoot,
      manager: "npm" as const,
      packageName,
      versions: { current: "1.0.0", wanted: "1.0.0", latest: "2.0.0" },
      versionSource: { kind: "registry" as const },
      classification: "major" as const,
      manifest: project.manifest,
      lockfile: resolutionRoot.lockfile,
    });
    await expect(
      adapter.apply({ resolutionRoot, updates: [update("core"), update("theme")] }, run.executor),
    ).resolves.toEqual([]);
    expect(run.calls[0]?.arguments).toEqual([
      "install",
      "core@2.0.0",
      "theme@2.0.0",
      "--workspace",
      "apps/web",
    ]);
  });
});
