import { relative } from "node:path";

import { z } from "zod";

import type {
  CargoDependencyAdapter,
  DependencyUpdate,
  ManagerFailure,
  ProcessResult,
} from "../domain/dependency-update.ts";
import { runResolutionProbe } from "./probe.ts";
import { classifyDependencyUpdate } from "./versions.ts";

const outdatedSchema = z.object({
  crate_name: z.string(),
  dependencies: z.array(
    z.object({ name: z.string(), project: z.string(), compat: z.string(), latest: z.string() }),
  ),
});
const metadataSchema = z.object({
  packages: z.array(
    z.object({
      id: z.string(),
      name: z.string(),
      manifest_path: z.string(),
      dependencies: z.array(
        z.object({ name: z.string(), rename: z.string().nullable().optional() }),
      ),
    }),
  ),
  workspace_members: z.array(z.string()),
});
const cargoEnvironment = { RUSTC_WRAPPER: "" };

function abnormality(
  message: string,
  result: Extract<ProcessResult, { kind: "process.completed" }>,
  executable = "cargo",
): ManagerFailure {
  return {
    kind: "manager.failed",
    manager: "cargo",
    executable,
    exitCode: result.exitCode,
    stdout: result.stdout,
    stderr: result.stderr,
    message,
  };
}

function lines(source: string): z.output<typeof outdatedSchema>[] | undefined {
  const results = source
    .trim()
    .split("\n")
    .filter(Boolean)
    .map((line) => {
      try {
        return outdatedSchema.safeParse(JSON.parse(line));
      } catch {
        return undefined;
      }
    });
  return results.every((result) => result !== undefined && result.success)
    ? results.map((result) => result.data)
    : undefined;
}

export function cargoDependencyAdapter(repositoryRoot: string): CargoDependencyAdapter {
  return {
    manager: "cargo",
    async inspect(request, executor) {
      const outdatedInvocation = {
        executable: "cargo",
        arguments: ["outdated", "--workspace", "--root-deps-only", "--format", "json"],
        cwd: request.resolutionRoot.path,
        environment: cargoEnvironment,
      };
      const metadataPromise = executor.run({
        executable: "cargo",
        arguments: ["metadata", "--format-version", "1", "--locked", "--no-deps"],
        cwd: request.resolutionRoot.path,
        environment: cargoEnvironment,
      });
      const outdatedPromise =
        request.packageNames.length === 0 ? executor.run(outdatedInvocation) : undefined;
      const metadata = await metadataPromise;
      if (metadata.kind === "process.unavailable" || metadata.exitCode !== 0)
        return {
          kind: "dependency-inspection",
          updates: [],
          abnormalities: [
            metadata.kind === "process.unavailable"
              ? {
                  kind: "manager.unavailable",
                  manager: "cargo",
                  executable: "cargo",
                  message: metadata.message,
                }
              : abnormality("cargo metadata failed.", metadata),
          ],
        };
      let metadataJson: unknown;
      try {
        metadataJson = JSON.parse(metadata.stdout);
      } catch {
        metadataJson = undefined;
      }
      const parsed = metadataSchema.safeParse(metadataJson);
      if (!parsed.success)
        return {
          kind: "dependency-inspection",
          updates: [],
          abnormalities: [abnormality("cargo metadata produced invalid JSON.", metadata)],
        };
      const workspacePackages = parsed.data.packages.filter((pkg) =>
        parsed.data.workspace_members.includes(pkg.id),
      );
      if (
        request.packageNames.length > 0 &&
        !workspacePackages.some((pkg) =>
          pkg.dependencies.some((dependency) =>
            request.packageNames.includes(dependency.rename ?? dependency.name),
          ),
        )
      ) {
        return { kind: "dependency-inspection", updates: [], abnormalities: [] };
      }
      const outdated = await (outdatedPromise ?? executor.run(outdatedInvocation));
      if (outdated.kind === "process.unavailable")
        return {
          kind: "dependency-inspection",
          updates: [],
          abnormalities: [
            {
              kind: "manager.unavailable",
              manager: "cargo",
              executable: "cargo-outdated",
              message: outdated.message,
            },
          ],
        };
      if (outdated.exitCode !== 0)
        return {
          kind: "dependency-inspection",
          updates: [],
          abnormalities: [abnormality("cargo outdated failed.", outdated, "cargo-outdated")],
        };
      const entries = lines(outdated.stdout);
      if (entries === undefined)
        return {
          kind: "dependency-inspection",
          updates: [],
          abnormalities: [
            abnormality("cargo outdated produced invalid JSON.", outdated, "cargo-outdated"),
          ],
        };
      const manifests = new Map(
        workspacePackages.map((pkg) => [pkg.name, relative(repositoryRoot, pkg.manifest_path)]),
      );
      const abnormalities: ManagerFailure[] = [];
      const updates: DependencyUpdate[] = entries.flatMap((entry) => {
        const manifest = manifests.get(entry.crate_name);
        const project = request.resolutionRoot.projects.find(
          (candidate) => candidate.manifest === manifest,
        );
        if (project === undefined) {
          abnormalities.push({
            kind: "manager.output.invalid",
            manager: "cargo",
            executable: "cargo-outdated",
            message: `cargo outdated could not associate workspace crate ${entry.crate_name} with a configured project.`,
            stdout: outdated.stdout,
            stderr: outdated.stderr,
          });
          return [];
        }
        return entry.dependencies
          .filter(
            (dependency) =>
              request.packageNames.length === 0 || request.packageNames.includes(dependency.name),
          )
          .map((dependency) => {
            const versions = {
              current: dependency.project,
              wanted: dependency.compat,
              latest: dependency.latest,
            };
            return {
              project,
              resolutionRoot: request.resolutionRoot,
              manager: "cargo",
              packageName: dependency.name,
              versions,
              versionSource: { kind: "lockfile", reason: "cargo-outdated" },
              classification: classifyDependencyUpdate(versions),
              manifest: project.manifest,
              lockfile: request.resolutionRoot.lockfile,
            };
          });
      });
      return { kind: "dependency-inspection", updates, abnormalities };
    },
    probe(request, executor) {
      return runResolutionProbe(
        request,
        {
          executable: "cargo",
          arguments: [
            "update",
            request.packageName,
            "--precise",
            request.candidateVersion,
            "--dry-run",
          ],
          cwd: request.resolutionRoot.path,
          environment: cargoEnvironment,
        },
        executor,
      );
    },
    async apply(request, executor) {
      const majorPackageNames = request.updates
        .filter((update) => update.classification === "major")
        .map((update) => update.packageName);
      const invocations = [
        ...(majorPackageNames.length === 0
          ? []
          : [
              [
                "upgrade",
                "--compatible",
                "ignore",
                "--incompatible",
                "allow",
                ...majorPackageNames.flatMap((packageName) => ["--package", packageName]),
              ],
            ]),
        ["upgrade", "--compatible", "allow", "--incompatible", "ignore"],
      ];
      for (const arguments_ of invocations) {
        const result = await executor.run({
          executable: "cargo",
          arguments: arguments_,
          cwd: request.resolutionRoot.path,
          environment: cargoEnvironment,
        });
        if (result.kind === "process.completed" && result.exitCode === 0) continue;
        return [
          result.kind === "process.unavailable"
            ? {
                kind: "manager.unavailable",
                manager: "cargo",
                executable: "cargo-upgrade",
                message: result.message,
              }
            : abnormality("cargo upgrade failed.", result, "cargo-upgrade"),
        ];
      }
      return [];
    },
  };
}
