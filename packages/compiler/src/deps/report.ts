import type {
  DependencyCandidateProbe,
  DependencyInspection,
  DependencyInventory,
  DependencyResolutionUpdate,
  DependencyResolutionRoot,
  DependencyUpdate,
} from "../domain/dependency-update.ts";

function updateReport(update: DependencyUpdate) {
  return {
    resolutionRootId: update.resolutionRoot.id,
    projectPath: update.project.path,
    manager: update.resolutionRoot.manager,
    packageName: update.packageName,
    current: update.current,
    candidates: update.candidates,
    manifest: update.project.manifest,
    lockfile: update.resolutionRoot.lockfile,
  };
}

export function dependencyUpdateReport(
  inventory: DependencyInventory,
  runs: readonly DependencyResolutionUpdate[],
) {
  return {
    version: 1,
    resolutionRoots: runs.map(({ resolutionRoot }) => resolutionRoot),
    untracked: inventory.untracked,
    abnormalities: inventory.abnormalities,
    runs: runs.map((result) =>
      result.kind === "supported"
        ? {
            resolutionRootId: result.resolutionRoot.id,
            planned: result.run.planned.map(({ dependency, target }) => ({
              ...updateReport(dependency),
              target,
            })),
            before: result.run.before.updates.map(updateReport),
            after: result.run.after.updates.map(updateReport),
            outputs: result.run.outputs,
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
      return {
        kind: probe.kind,
        request,
        exitCode: probe.exitCode,
        ...(probe.diagnostic.kind === "manager"
          ? { diagnostic: probe.diagnostic }
          : { stdout: probe.stdout, stderr: probe.stderr }),
      };
    case "candidate.failed":
      return { kind: probe.kind, request, error: probe.error };
  }
}

export function dependencyCheckReport(
  inventory: DependencyInventory,
  resolutionRoots: readonly DependencyResolutionRoot[],
  inspections: readonly {
    readonly resolutionRoot: DependencyResolutionRoot;
    readonly inspection: DependencyInspection;
  }[],
  probes: readonly DependencyCandidateProbe[],
) {
  return {
    version: 1,
    resolutionRoots,
    untracked: inventory.untracked,
    abnormalities: inventory.abnormalities,
    inspections: inspections.map(({ resolutionRoot, inspection }) => ({
      resolutionRootId: resolutionRoot.id,
      updates: inspection.updates.map(updateReport),
      outputs: inspection.outputs,
      abnormalities: inspection.abnormalities,
    })),
    probes: probes.map(probeReport),
  };
}
