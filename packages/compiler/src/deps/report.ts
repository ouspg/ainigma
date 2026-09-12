import type {
  DependencyCandidateProbe,
  DependencyInspection,
  DependencyInventory,
  DependencyResolutionRoot,
  DependencyUpdate,
  DependencyUpdateRun,
} from "../domain/dependency-update.ts";

function updateReport(update: DependencyUpdate) {
  return {
    resolutionRootId: update.resolutionRoot.id,
    projectPath: update.project.path,
    manager: update.manager,
    packageName: update.packageName,
    versions: update.versions,
    versionSource: update.versionSource,
    classification: update.classification,
    manifest: update.manifest,
    lockfile: update.lockfile,
  };
}

export function dependencyUpdateReport(
  inventory: DependencyInventory,
  runs: readonly (
    | { readonly resolutionRoot: DependencyResolutionRoot; readonly run: DependencyUpdateRun }
    | {
        readonly resolutionRoot: DependencyResolutionRoot;
        readonly abnormalities: readonly string[];
      }
  )[],
) {
  return {
    version: 1,
    resolutionRoots: inventory.resolutionRoots,
    untracked: inventory.untracked,
    abnormalities: inventory.abnormalities,
    runs: runs.map((result) =>
      "run" in result
        ? {
            resolutionRootId: result.resolutionRoot.id,
            before: result.run.before.updates.map(updateReport),
            after: result.run.after.updates.map(updateReport),
            abnormalities: result.run.abnormalities,
          }
        : {
            resolutionRootId: result.resolutionRoot.id,
            abnormalities: result.abnormalities,
          },
    ),
  };
}

function probeReport(probe: DependencyCandidateProbe) {
  const request = {
    resolutionRootId: probe.request.resolutionRoot.id,
    projectPath: probe.request.project.path,
    packageName: probe.request.packageName,
    candidateVersion: probe.request.candidateVersion,
  };
  switch (probe.kind) {
    case "candidate.resolvable":
      return { kind: probe.kind, request, verification: probe.verification };
    case "candidate.rejected":
      return probe.diagnostic.kind === "manager"
        ? {
            kind: probe.kind,
            request,
            exitCode: probe.exitCode,
            diagnostic: probe.diagnostic,
          }
        : {
            kind: probe.kind,
            request,
            exitCode: probe.exitCode,
            stdout: probe.stdout,
            stderr: probe.stderr,
          };
    case "candidate.failed":
      return { kind: probe.kind, request, error: probe.error };
  }
}

export function dependencyCheckReport(
  inventory: DependencyInventory,
  resolutionRoots: readonly DependencyResolutionRoot[],
  inspectedRoots: readonly DependencyResolutionRoot[],
  inspections: readonly DependencyInspection[],
  probes: readonly DependencyCandidateProbe[],
) {
  return {
    version: 1,
    resolutionRoots,
    untracked: inventory.untracked,
    abnormalities: inventory.abnormalities,
    inspections: inspections.map((inspection, index) => ({
      resolutionRootId: inspectedRoots[index]?.id ?? "unknown",
      updates: inspection.updates.map(updateReport),
      abnormalities: inspection.abnormalities,
    })),
    probes: probes.map(probeReport),
  };
}
