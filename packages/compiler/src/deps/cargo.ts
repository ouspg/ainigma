import { relative } from "node:path";

import { z } from "zod";

import type {
  DependencyAdapter,
  DependencyUpdate,
  ManagerFailure,
} from "../domain/dependency-update.ts";
import { packageNameSchema } from "../domain/dependency-update.ts";
import { invalidManagerOutput, managerFailed, managerUnavailable } from "./manager-failure.ts";
import { runResolutionProbe } from "./probe.ts";
import { dependencyVersions } from "./versions.ts";

const outdatedSchema = z.object({
  crate_name: z.string().min(1),
  dependencies: z.array(
    z.object({
      name: z.string().min(1),
      project: z.string().min(1),
      compat: z.string().min(1),
      latest: z.string().min(1),
    }),
  ),
});
const metadataSchema = z.object({
  packages: z.array(
    z.object({
      id: z.string().min(1),
      name: z.string().min(1),
      manifest_path: z.string().min(1),
      dependencies: z.array(z.object({ name: z.string().min(1) })),
    }),
  ),
  workspace_members: z.array(z.string().min(1)),
});
const cargoEnvironment = { RUSTC_WRAPPER: "" };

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

export function cargoDependencyAdapter(repositoryRoot: string): DependencyAdapter<"cargo"> {
  return {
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
          updates: [],
          abnormalities: [
            metadata.kind === "process.unavailable"
              ? managerUnavailable("cargo", "cargo", metadata.message)
              : managerFailed("cargo", "cargo", "cargo metadata failed.", metadata),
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
          updates: [],
          abnormalities: [
            invalidManagerOutput(
              "cargo",
              "cargo",
              "cargo metadata produced invalid JSON.",
              metadata,
            ),
          ],
        };
      const workspacePackages = parsed.data.packages.filter((pkg) =>
        parsed.data.workspace_members.includes(pkg.id),
      );
      if (
        request.packageNames.length > 0 &&
        !workspacePackages.some((pkg) =>
          pkg.dependencies.some((dependency) =>
            request.packageNames.some((selected) => selected === dependency.name),
          ),
        )
      ) {
        return { updates: [], abnormalities: [] };
      }
      const outdated = await (outdatedPromise ?? executor.run(outdatedInvocation));
      if (outdated.kind === "process.unavailable")
        return {
          updates: [],
          abnormalities: [managerUnavailable("cargo", "cargo-outdated", outdated.message)],
        };
      if (outdated.exitCode !== 0)
        return {
          updates: [],
          abnormalities: [
            managerFailed("cargo", "cargo-outdated", "cargo outdated failed.", outdated),
          ],
        };
      const entries = lines(outdated.stdout);
      if (entries === undefined)
        return {
          updates: [],
          abnormalities: [
            invalidManagerOutput(
              "cargo",
              "cargo-outdated",
              "cargo outdated produced invalid JSON.",
              outdated,
            ),
          ],
        };
      const manifests = new Map(
        workspacePackages.map((pkg) => [pkg.name, relative(repositoryRoot, pkg.manifest_path)]),
      );
      const abnormalities: ManagerFailure<"cargo">[] = [];
      const updates: DependencyUpdate<"cargo">[] = entries.flatMap((entry) => {
        const manifest = manifests.get(entry.crate_name);
        const project = request.resolutionRoot.projects.find(
          (candidate) => candidate.manifest === manifest,
        );
        if (project === undefined) {
          abnormalities.push(
            invalidManagerOutput(
              "cargo",
              "cargo-outdated",
              `cargo outdated could not associate workspace crate ${entry.crate_name} with a configured project.`,
              outdated,
            ),
          );
          return [];
        }
        return entry.dependencies
          .filter(
            (dependency) =>
              request.packageNames.length === 0 ||
              request.packageNames.some((selected) => selected === dependency.name),
          )
          .map((dependency) => {
            const versions = dependencyVersions(
              dependency.project,
              dependency.compat,
              dependency.latest,
            );
            return {
              project,
              resolutionRoot: request.resolutionRoot,
              packageName: packageNameSchema.parse(dependency.name),
              ...versions,
            };
          });
      });
      return { updates, abnormalities };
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
      const targets = Map.groupBy(request.updates, ({ dependency }) => dependency.packageName);
      for (const [packageName, updates] of targets) {
        if (new Set(updates.map(({ target }) => target.version)).size > 1) {
          return [
            {
              kind: "manager.capability.unavailable",
              manager: "cargo",
              capability: "update",
              message: `Cargo cannot apply multiple versions of ${packageName} across one workspace in a single update.`,
            },
          ];
        }
      }
      const packageSpecs = (kind: "compatible" | "major") => [
        ...new Set(
          request.updates
            .filter((update) => update.target.kind === kind)
            .map((update) => `${update.dependency.packageName}@${update.target.version}`),
        ),
      ];
      const majorPackages = packageSpecs("major");
      const compatiblePackages = packageSpecs("compatible");
      const invocations = [
        ...(majorPackages.length === 0
          ? []
          : [
              [
                "upgrade",
                "--compatible",
                "ignore",
                "--incompatible",
                "allow",
                ...majorPackages.flatMap((packageName) => ["--package", packageName]),
              ],
            ]),
        ...(compatiblePackages.length === 0
          ? []
          : [
              [
                "upgrade",
                "--compatible",
                "allow",
                "--incompatible",
                "ignore",
                ...compatiblePackages.flatMap((packageName) => ["--package", packageName]),
              ],
            ]),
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
            ? managerUnavailable("cargo", "cargo-upgrade", result.message)
            : managerFailed("cargo", "cargo-upgrade", "cargo upgrade failed.", result),
        ];
      }
      return [];
    },
  };
}
