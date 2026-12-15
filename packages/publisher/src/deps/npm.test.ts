import { fileURLToPath } from "node:url";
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
import { npmDependencyAdapter } from "./npm.ts";
import { runDependencyUpdate } from "./update.ts";
import { candidate } from "./versions.ts";

const repositoryRoot = fileURLToPath(new URL("../../../../", import.meta.url));

function root(): DependencyResolutionRoot<"npm"> {
  const path = projectPathSchema.parse(".");
  return {
    id: resolutionRootIdSchema.parse("npm-workspace"),
    path,
    manager: "npm",
    manifest: projectPathSchema.parse("package.json"),
    lockfile: projectPathSchema.parse("package-lock.json"),
    projects: [{ path, manifest: projectPathSchema.parse("package.json") }],
  };
}

function rootWithWebWorkspace(): DependencyResolutionRoot<"npm"> {
  const resolutionRoot = root();
  return {
    ...resolutionRoot,
    projects: [
      ...resolutionRoot.projects,
      {
        path: projectPathSchema.parse("apps/web"),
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
        "@supabase/supabase-js": {
          current: "5.0.0",
          wanted: "5.1.0",
          latest: "6.0.0",
          dependent: "ainigma-monorepo",
        },
      }),
    ]);
    const inspection = await npmDependencyAdapter(repositoryRoot).inspect(
      { resolutionRoot: root(), packageNames: [], intent: "report" },
      run.executor,
    );
    expect(run.calls[0]).toEqual({
      executable: "npm",
      arguments: ["outdated", "--json", "--workspaces", "--include-workspace-root"],
      cwd: ".",
    });
    expect(inspection.abnormalities).toEqual([]);
    expect(inspection.updates[0]).toMatchObject({
      packageName: "@supabase/supabase-js",
      current: "5.0.0",
      candidates: { kind: "compatible-and-major", compatible: "5.1.0", major: "6.0.0" },
    });
  });

  it("re-inspects after the whole-workspace compatible update", async () => {
    const outdated = JSON.stringify({
      "@supabase/supabase-js": {
        current: "5.0.0",
        wanted: "5.1.0",
        latest: "5.1.0",
        dependent: "ainigma-monorepo",
      },
    });
    const run = executor([outdated, "", "{}"]);
    const resolutionRoot = root();
    const adapter = npmDependencyAdapter(repositoryRoot);
    const before = await adapter.inspect(
      { resolutionRoot, packageNames: [], intent: "update" },
      run.executor,
    );
    const dependency = before.updates[0];
    if (dependency === undefined) throw new Error("expected an update");
    const target = candidate(dependency, "compatible");
    if (target === undefined) throw new Error("expected a compatible candidate");
    const result = await runDependencyUpdate(
      adapter,
      resolutionRoot,
      [{ dependency, target }],
      [],
      run.executor,
      before,
    );
    expect(result.abnormalities).toEqual([]);
    expect(run.calls.map((call) => call.arguments)).toEqual([
      ["outdated", "--json", "--workspaces", "--include-workspace-root"],
      ["install", "@supabase/supabase-js@5.1.0", "--workspaces=false"],
      ["outdated", "--json", "--workspaces", "--include-workspace-root"],
    ]);
  });

  it("fails when reinspection still reports a different current version", async () => {
    const outdated = JSON.stringify({
      "@supabase/supabase-js": {
        current: "5.0.0",
        wanted: "5.1.0",
        latest: "5.1.0",
        dependent: "ainigma-monorepo",
      },
    });
    const run = executor([outdated, "", outdated]);
    const resolutionRoot = root();
    const adapter = npmDependencyAdapter(repositoryRoot);
    const before = await adapter.inspect(
      { resolutionRoot, packageNames: [], intent: "update" },
      run.executor,
    );
    const dependency = before.updates[0];
    if (dependency === undefined) throw new Error("expected an update");
    const target = candidate(dependency, "compatible");
    if (target === undefined) throw new Error("expected a compatible candidate");
    const result = await runDependencyUpdate(
      adapter,
      resolutionRoot,
      [{ dependency, target }],
      [],
      run.executor,
      before,
    );
    expect(result.abnormalities).toMatchObject([
      {
        kind: "manager.update.incomplete",
        packageName: "@supabase/supabase-js",
        expected: "5.1.0",
        actual: "5.0.0",
      },
    ]);
  });

  it("normalizes npm's per-workspace arrays for one package", async () => {
    const run = executor([
      JSON.stringify({
        "@supabase/supabase-js": [
          { current: "5.0.0", wanted: "5.1.0", latest: "5.1.0", dependent: "ainigma-monorepo" },
        ],
      }),
    ]);
    const inspection = await npmDependencyAdapter(repositoryRoot).inspect(
      { resolutionRoot: root(), packageNames: [], intent: "report" },
      run.executor,
    );
    expect(inspection.abnormalities).toEqual([]);
    expect(inspection.updates).toHaveLength(1);
    expect(inspection.updates[0]?.packageName).toBe("@supabase/supabase-js");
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
    const inspection = await npmDependencyAdapter(repositoryRoot).inspect(
      { resolutionRoot: rootWithWebWorkspace(), packageNames: [], intent: "report" },
      run.executor,
    );
    expect(inspection.abnormalities).toEqual([]);
    expect(inspection.updates[0]?.project.path).toBe("apps/web");
  });

  it("ignores package dependents and normalizes selected packages by manifest owner", async () => {
    const run = executor([
      JSON.stringify({
        "@astryxdesign/core": [
          {
            current: "0.5.4",
            wanted: "0.5.4",
            latest: "0.6.0",
            dependent: "@astryxdesign/theme-neutral",
          },
          { current: "0.5.4", wanted: "0.5.4", latest: "0.6.0", dependent: "web" },
        ],
        "@astryxdesign/theme-neutral": {
          current: "0.5.4",
          wanted: "0.5.4",
          latest: "0.6.0",
          dependent: "web",
        },
      }),
    ]);
    const inspection = await npmDependencyAdapter(repositoryRoot).inspect(
      { resolutionRoot: rootWithWebWorkspace(), packageNames: [], intent: "report" },
      run.executor,
    );
    expect(inspection.abnormalities).toEqual([]);
    expect(inspection.updates.map((update) => [update.project.path, update.packageName])).toEqual([
      ["apps/web", "@astryxdesign/core"],
      ["apps/web", "@astryxdesign/theme-neutral"],
    ]);
  });

  it("rejects conflicting version rows for the same workspace package", async () => {
    const run = executor([
      JSON.stringify({
        "@astrojs/mdx": [
          { current: "7.0.8", wanted: "7.0.8", latest: "8.0.1", dependent: "web" },
          { current: "7.0.8", wanted: "7.0.8", latest: "9.0.0", dependent: "web" },
        ],
      }),
    ]);
    const inspection = await npmDependencyAdapter(repositoryRoot).inspect(
      { resolutionRoot: rootWithWebWorkspace(), packageNames: [], intent: "report" },
      run.executor,
    );
    expect(inspection.updates).toEqual([]);
    expect(inspection.abnormalities).toMatchObject([
      {
        kind: "manager.output.invalid",
        manager: "npm",
        message:
          "npm outdated reported conflicting versions of @astrojs/mdx that could not be associated with apps/web.",
      },
    ]);
  });

  it("probes an exact npm candidate in its owning workspace", async () => {
    const resolutionRoot = rootWithWebWorkspace();
    const project = resolutionRoot.projects.find((candidate) => candidate.path === "apps/web");
    if (project === undefined) throw new Error("expected web workspace");
    const run = executor(["{}"]);
    const probe = await npmDependencyAdapter(repositoryRoot).probe(
      {
        resolutionRoot,
        project,
        packageName: packageNameSchema.parse("typescript"),
        candidateVersion: dependencyVersionSchema.parse("7.0.2"),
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
    const probe = await npmDependencyAdapter(repositoryRoot).probe(
      {
        resolutionRoot,
        project,
        packageName: packageNameSchema.parse("@astryxdesign/theme-neutral"),
        candidateVersion: dependencyVersionSchema.parse("0.6.0"),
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
    const adapter = npmDependencyAdapter(repositoryRoot);
    const update = (name: string) => ({
      dependency: {
        project,
        resolutionRoot,
        packageName: packageNameSchema.parse(name),
        current: dependencyVersionSchema.parse("1.0.0"),
        candidates: { kind: "major" as const, major: dependencyVersionSchema.parse("2.0.0") },
      },
      target: { kind: "major" as const, version: dependencyVersionSchema.parse("2.0.0") },
    });
    await expect(
      adapter.apply({ resolutionRoot, updates: [update("core"), update("theme")] }, run.executor),
    ).resolves.toMatchObject({ performed: true, abnormalities: [] });
    expect(run.calls[0]?.arguments).toEqual([
      "install",
      "core@2.0.0",
      "theme@2.0.0",
      "--workspace",
      "apps/web",
    ]);
  });
});
