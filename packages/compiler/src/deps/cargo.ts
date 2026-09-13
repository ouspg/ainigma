import { relative } from "node:path";

import { z } from "zod";

import type {
  DependencyAdapter,
  DependencyInspection,
  DependencyInspectionRequest,
  DependencyProject,
  DependencyUpdate,
  ManagerFailure,
  ManagerOutput,
  PlannedDependencyUpdate,
  ProcessExecutor,
  ProcessInvocation,
  ProcessResult,
  ProjectPath,
} from "../domain/dependency-update.ts";
import { packageNameSchema, projectPathSchema } from "../domain/dependency-update.ts";
import {
  invalidManagerOutput,
  managerFailed,
  managerOutput,
  managerUnavailable,
} from "./manager-failure.ts";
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
const cargoEnvironment = { RUSTC_WRAPPER: "" };
type CompletedProcess = Extract<ProcessResult, { readonly kind: "process.completed" }>;
type CargoInspection = DependencyInspection<"cargo">;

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

function relativeToRoot(rootPath: string, childPath: string): ProjectPath {
  return projectPathSchema.parse(relative(rootPath, childPath) || ".");
}

function outdatedInvocation(
  request: DependencyInspectionRequest<"cargo">,
  project: DependencyProject,
): ProcessInvocation {
  return {
    executable: "cargo",
    arguments: [
      "outdated",
      "--manifest-path",
      relativeToRoot(request.resolutionRoot.path, project.manifest),
      "--root-deps-only",
      "--format",
      "json",
    ],
    cwd: request.resolutionRoot.path,
    environment: cargoEnvironment,
  };
}

function lockfileInvocation(
  request: DependencyInspectionRequest<"cargo">,
  dryRun: boolean,
): ProcessInvocation {
  return {
    executable: "cargo",
    arguments: ["update", "--color", "never", ...(dryRun ? ["--dry-run"] : [])],
    cwd: request.resolutionRoot.path,
    environment: cargoEnvironment,
  };
}

function reportedVersion(value: string): string | undefined {
  return value === "Removed" ? undefined : value;
}

function cargoVersions(
  dependency: z.output<typeof outdatedSchema>["dependencies"][number],
): Pick<DependencyUpdate<"cargo">, "current" | "candidates"> {
  return dependencyVersions(
    reportedVersion(dependency.project),
    reportedVersion(dependency.compat),
    reportedVersion(dependency.latest),
  );
}

function normalizeOutdated(
  request: DependencyInspectionRequest<"cargo">,
  project: DependencyProject,
  result: CompletedProcess,
): CargoInspection {
  const entries = lines(result.stdout);
  if (entries === undefined) {
    return {
      updates: [],
      outputs: [],
      abnormalities: [
        invalidManagerOutput(
          "cargo",
          "cargo-outdated",
          "cargo outdated produced invalid JSON.",
          result,
        ),
      ],
    };
  }
  return {
    updates: entries.flatMap((entry) =>
      entry.dependencies
        .filter(
          (dependency) =>
            request.packageNames.length === 0 ||
            request.packageNames.some((selected) => selected === dependency.name),
        )
        .map((dependency): DependencyUpdate<"cargo"> => ({
          project,
          resolutionRoot: request.resolutionRoot,
          packageName: packageNameSchema.parse(dependency.name),
          ...cargoVersions(dependency),
        })),
    ),
    outputs: [],
    abnormalities: [],
  };
}

async function inspectProject(
  request: DependencyInspectionRequest<"cargo">,
  project: DependencyProject,
  executor: ProcessExecutor,
): Promise<CargoInspection> {
  const invocation = outdatedInvocation(request, project);
  const result = await executor.run(invocation);
  if (result.kind === "process.unavailable") {
    return {
      updates: [],
      outputs: [],
      abnormalities: [managerUnavailable("cargo", "cargo-outdated", result.message)],
    };
  }
  if (result.exitCode !== 0) {
    return {
      updates: [],
      outputs: [],
      abnormalities: [managerFailed("cargo", "cargo-outdated", "cargo outdated failed.", result)],
    };
  }
  return normalizeOutdated(request, project, result);
}

async function lockfileCheck(
  request: DependencyInspectionRequest<"cargo">,
  executor: ProcessExecutor,
): Promise<CargoInspection> {
  if (request.intent !== "report") return { updates: [], outputs: [], abnormalities: [] };
  const invocation = lockfileInvocation(request, true);
  const result = await executor.run(invocation);
  if (result.kind === "process.unavailable") {
    return {
      updates: [],
      outputs: [],
      abnormalities: [managerUnavailable("cargo", "cargo", result.message)],
    };
  }
  if (result.exitCode !== 0) {
    return {
      updates: [],
      outputs: [],
      abnormalities: [managerFailed("cargo", "cargo", "cargo update --dry-run failed.", result)],
    };
  }
  return {
    updates: [],
    outputs:
      result.stdout.trim().length === 0 && result.stderr.trim().length === 0
        ? []
        : [managerOutput("cargo", "lockfile.check", invocation, result)],
    abnormalities: [],
  };
}

function mergeInspections(inspections: readonly CargoInspection[]): CargoInspection {
  return {
    updates: inspections.flatMap((inspection) => inspection.updates),
    outputs: inspections.flatMap((inspection) => inspection.outputs),
    abnormalities: inspections.flatMap((inspection) => inspection.abnormalities),
  };
}

function packageSpecs(
  updates: readonly PlannedDependencyUpdate<"cargo">[],
  kind: "compatible" | "major",
): readonly string[] {
  return [
    ...new Set(
      updates
        .filter((update) => update.target.kind === kind)
        .map((update) => `${update.dependency.packageName}@${update.target.version}`),
    ),
  ];
}

type UpgradeInvocations =
  | { readonly kind: "ok"; readonly invocations: readonly ProcessInvocation[] }
  | { readonly kind: "failed"; readonly abnormality: ManagerFailure<"cargo"> };

function upgradeInvocations(request: {
  readonly resolutionRoot: DependencyInspectionRequest<"cargo">["resolutionRoot"];
  readonly updates: readonly PlannedDependencyUpdate<"cargo">[];
}): UpgradeInvocations {
  const targets = Map.groupBy(request.updates, ({ dependency }) => dependency.packageName);
  for (const [packageName, updates] of targets) {
    if (new Set(updates.map(({ target }) => target.version)).size > 1) {
      return {
        kind: "failed",
        abnormality: {
          kind: "manager.capability.unavailable",
          manager: "cargo",
          capability: "update",
          message: `Cargo cannot apply multiple versions of ${packageName} across one workspace in a single update.`,
        },
      };
    }
  }
  const majors = packageSpecs(request.updates, "major");
  const compatible = packageSpecs(request.updates, "compatible");
  return {
    kind: "ok",
    invocations: [
      ...(majors.length === 0
        ? []
        : [
            {
              executable: "cargo",
              arguments: [
                "upgrade",
                "--compatible",
                "ignore",
                "--incompatible",
                "allow",
                ...majors.flatMap((packageName) => ["--package", packageName]),
              ],
              cwd: request.resolutionRoot.path,
              environment: cargoEnvironment,
            },
          ]),
      ...(compatible.length === 0
        ? []
        : [
            {
              executable: "cargo",
              arguments: [
                "upgrade",
                "--compatible",
                "allow",
                "--incompatible",
                "ignore",
                ...compatible.flatMap((packageName) => ["--package", packageName]),
              ],
              cwd: request.resolutionRoot.path,
              environment: cargoEnvironment,
            },
          ]),
    ],
  };
}

export function cargoDependencyAdapter(): DependencyAdapter<"cargo"> {
  return {
    async inspect(request, executor) {
      return mergeInspections([
        ...(await Promise.all(
          request.resolutionRoot.projects.map((project) =>
            inspectProject(request, project, executor),
          ),
        )),
        await lockfileCheck(request, executor),
      ]);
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
      const outputs: ManagerOutput<"cargo">[] = [];
      let performed = false;
      const upgrade = upgradeInvocations(request);
      if (upgrade.kind === "failed") {
        return { performed, outputs, abnormalities: [upgrade.abnormality] };
      }
      for (const invocation of upgrade.invocations) {
        const result = await executor.run(invocation);
        if (result.kind === "process.completed" && result.exitCode === 0) {
          performed = true;
          if (result.stdout.trim().length > 0 || result.stderr.trim().length > 0) {
            outputs.push(managerOutput("cargo", "manifest.update", invocation, result));
          }
          continue;
        }
        return {
          performed,
          outputs,
          abnormalities: [
            result.kind === "process.unavailable"
              ? managerUnavailable("cargo", "cargo-upgrade", result.message)
              : managerFailed("cargo", "cargo-upgrade", "cargo upgrade failed.", result),
          ],
        };
      }
      const invocation = lockfileInvocation(
        { resolutionRoot: request.resolutionRoot, packageNames: [], intent: "update" },
        false,
      );
      const result = await executor.run(invocation);
      if (result.kind === "process.completed" && result.exitCode === 0) {
        return {
          performed: true,
          outputs:
            result.stdout.trim().length === 0 && result.stderr.trim().length === 0
              ? outputs
              : [...outputs, managerOutput("cargo", "lockfile.update", invocation, result)],
          abnormalities: [],
        };
      }
      return {
        performed,
        outputs,
        abnormalities: [
          result.kind === "process.unavailable"
            ? managerUnavailable("cargo", "cargo", result.message)
            : managerFailed("cargo", "cargo", "cargo update failed.", result),
        ],
      };
    },
  };
}
