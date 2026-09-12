import type {
  CargoDependencyAdapter,
  DependencyInspection,
  DependencyUpdate,
  DependencyUpdateRun,
  DependencyUpdatePlan,
  DependencyUpdateSelection,
  NpmDependencyAdapter,
  ProcessExecutor,
} from "../domain/dependency-update.ts";

export type UpdatableDependencyAdapter = NpmDependencyAdapter | CargoDependencyAdapter;

export function selectedUpdates(
  inspection: DependencyInspection,
  plan: DependencyUpdatePlan,
): readonly DependencyUpdate[] {
  return inspection.updates.flatMap((update) => {
    if (plan.approvedMajorUpdates.some((selection) => matches(update, selection))) {
      return [{ ...update, classification: "major" }];
    }
    return plan.includeCompatible && update.classification === "compatible" ? [update] : [];
  });
}

function matches(update: DependencyUpdate, selection: DependencyUpdateSelection): boolean {
  return (
    update.resolutionRoot.id === selection.resolutionRootId &&
    update.project.path === selection.projectPath &&
    update.packageName === selection.packageName &&
    update.versions.latest === selection.candidateVersion
  );
}

export async function runDependencyUpdate(
  adapter: UpdatableDependencyAdapter,
  resolutionRoot: Parameters<UpdatableDependencyAdapter["inspect"]>[0]["resolutionRoot"],
  plan: DependencyUpdatePlan,
  packageNames: readonly string[],
  executor: ProcessExecutor,
  before?: DependencyInspection,
): Promise<DependencyUpdateRun> {
  const request = { resolutionRoot, packageNames };
  const initial = before ?? (await adapter.inspect(request, executor));
  if (initial.abnormalities.length > 0) {
    return {
      kind: "dependency-update-run",
      before: initial,
      after: initial,
      abnormalities: initial.abnormalities,
    };
  }
  const updates = selectedUpdates(initial, plan);
  if (updates.length === 0) {
    return { kind: "dependency-update-run", before: initial, after: initial, abnormalities: [] };
  }
  const abnormalities = await adapter.apply({ resolutionRoot, updates }, executor);
  if (abnormalities.length > 0) {
    const after = await adapter.inspect(request, executor);
    return {
      kind: "dependency-update-run",
      before: initial,
      after,
      abnormalities: [...abnormalities, ...after.abnormalities],
    };
  }
  const after = await adapter.inspect(request, executor);
  return {
    kind: "dependency-update-run",
    before: initial,
    after,
    abnormalities: after.abnormalities,
  };
}
