import type {
  DependencyCandidateProbe,
  DependencyAdapter,
  DependencyInspection,
  DependencyResolutionRoot,
  ManagerFailure,
  PlannedDependencyUpdate,
  ProcessExecutor,
  PackageName,
} from "../domain/dependency-update.ts";
import { cargoDependencyAdapter } from "./cargo.ts";
import { npmDependencyAdapter } from "./npm.ts";

type InspectedResolutionRoot =
  | {
      readonly kind: "npm";
      readonly resolutionRoot: DependencyResolutionRoot<"npm">;
      readonly adapter: DependencyAdapter<"npm">;
      readonly inspection: DependencyInspection<"npm">;
    }
  | {
      readonly kind: "cargo";
      readonly resolutionRoot: DependencyResolutionRoot<"cargo">;
      readonly adapter: DependencyAdapter<"cargo">;
      readonly inspection: DependencyInspection<"cargo">;
    }
  | {
      readonly kind: "unsupported";
      readonly resolutionRoot: DependencyResolutionRoot<"deno" | "nix">;
      readonly inspection: DependencyInspection<"deno" | "nix">;
    };

export async function inspectResolutionRoot(
  repositoryRoot: string,
  resolutionRoot: DependencyResolutionRoot,
  executor: ProcessExecutor,
  packageNames: readonly PackageName[] = [],
  intent: "report" | "update" = "report",
): Promise<InspectedResolutionRoot> {
  if (resolutionRoot.manager === "npm") {
    const adapter = npmDependencyAdapter(repositoryRoot);
    return {
      kind: "npm",
      resolutionRoot,
      adapter,
      inspection: await adapter.inspect({ resolutionRoot, packageNames, intent }, executor),
    };
  }
  if (resolutionRoot.manager === "cargo") {
    const adapter = cargoDependencyAdapter();
    return {
      kind: "cargo",
      resolutionRoot,
      adapter,
      inspection: await adapter.inspect({ resolutionRoot, packageNames, intent }, executor),
    };
  }
  if (packageNames.length > 0) {
    return {
      kind: "unsupported",
      resolutionRoot,
      inspection: { updates: [], outputs: [], abnormalities: [] },
    };
  }
  const abnormality: ManagerFailure<"deno" | "nix"> = {
    kind: "manager.capability.unavailable",
    manager: resolutionRoot.manager,
    capability: "inspect",
    message: `Dependency inspection is not implemented for ${resolutionRoot.manager}.`,
  };
  return {
    kind: "unsupported",
    resolutionRoot,
    inspection: { updates: [], outputs: [], abnormalities: [abnormality] },
  };
}

export function probeDependencyCandidate(
  repositoryRoot: string,
  update: PlannedDependencyUpdate,
  executor: ProcessExecutor,
): Promise<DependencyCandidateProbe> {
  const dependency = update.dependency;
  const resolutionRoot = dependency.resolutionRoot;
  if (resolutionRoot.manager === "npm") {
    return npmDependencyAdapter(repositoryRoot).probe(
      {
        resolutionRoot,
        project: dependency.project,
        packageName: dependency.packageName,
        candidateVersion: update.target.version,
      },
      executor,
    );
  }
  if (resolutionRoot.manager === "cargo") {
    return cargoDependencyAdapter().probe(
      {
        resolutionRoot,
        project: dependency.project,
        packageName: dependency.packageName,
        candidateVersion: update.target.version,
      },
      executor,
    );
  }
  const request = {
    resolutionRoot,
    project: dependency.project,
    packageName: dependency.packageName,
    candidateVersion: update.target.version,
  };
  return Promise.resolve({
    kind: "candidate.failed",
    request,
    error: {
      kind: "manager.capability.unavailable",
      manager: dependency.resolutionRoot.manager,
      capability: "probe",
      message: `Dependency probing is not implemented for ${dependency.resolutionRoot.manager}.`,
    },
  });
}
