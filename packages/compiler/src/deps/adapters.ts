import type {
  DependencyCandidateProbe,
  DependencyInspection,
  DependencyResolutionRoot,
  DependencyUpdate,
  ManagerFailure,
  ProcessExecutor,
} from "../domain/dependency-update.ts";
import { cargoDependencyAdapter } from "./cargo.ts";
import { npmDependencyAdapter } from "./npm.ts";
import type { UpdatableDependencyAdapter } from "./update.ts";

export function dependencyAdapter(
  repositoryRoot: string,
  resolutionRoot: DependencyResolutionRoot,
): UpdatableDependencyAdapter | undefined {
  switch (resolutionRoot.manager) {
    case "npm":
      return npmDependencyAdapter(repositoryRoot);
    case "cargo":
      return cargoDependencyAdapter(repositoryRoot);
    case "deno":
    case "nix":
      return undefined;
  }
}

export function inspectResolutionRoot(
  repositoryRoot: string,
  resolutionRoot: DependencyResolutionRoot,
  executor: ProcessExecutor,
  packageNames: readonly string[] = [],
): Promise<DependencyInspection> {
  const adapter = dependencyAdapter(repositoryRoot, resolutionRoot);
  if (adapter !== undefined) return adapter.inspect({ resolutionRoot, packageNames }, executor);
  const abnormality: ManagerFailure = {
    kind: "manager.capability.unavailable",
    manager: resolutionRoot.manager,
    capability: "inspect",
    message: `Dependency inspection is not implemented for ${resolutionRoot.manager}.`,
  };
  return Promise.resolve({
    kind: "dependency-inspection",
    updates: [],
    abnormalities: [abnormality],
  });
}

export function probeDependencyCandidate(
  repositoryRoot: string,
  update: DependencyUpdate,
  executor: ProcessExecutor,
): Promise<DependencyCandidateProbe> {
  const candidateVersion = update.versions.latest;
  const request = {
    resolutionRoot: update.resolutionRoot,
    project: update.project,
    packageName: update.packageName,
    candidateVersion: candidateVersion ?? "unknown",
  };
  const adapter = dependencyAdapter(repositoryRoot, update.resolutionRoot);
  if (candidateVersion !== undefined && adapter !== undefined) {
    return adapter.probe(request, executor);
  }
  return Promise.resolve({
    kind: "candidate.failed",
    request,
    error:
      candidateVersion === undefined
        ? {
            kind: "manager.output.invalid",
            manager: update.manager,
            executable: update.manager,
            message: "A major candidate has no latest version.",
            stdout: "",
            stderr: "",
          }
        : {
            kind: "manager.capability.unavailable",
            manager: update.manager,
            capability: "probe",
            message: `Dependency probing is not implemented for ${update.manager}.`,
          },
  });
}
