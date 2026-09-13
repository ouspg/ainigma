import type {
  DependencyAdapter,
  DependencyInspection,
  DependencyUpdateRun,
  ManagerFailure,
  PackageManager,
  PackageName,
  PlannedDependencyUpdate,
  ProcessExecutor,
  DependencyResolutionRoot,
} from "../domain/dependency-update.ts";

function incompleteUpdates<M extends PackageManager>(
  planned: readonly PlannedDependencyUpdate<M>[],
  after: DependencyInspection<M>,
): readonly ManagerFailure<M>[] {
  return planned.flatMap(({ dependency, target }): readonly ManagerFailure<M>[] => {
    const remaining = after.updates.find(
      (update) =>
        update.project.path === dependency.project.path &&
        update.packageName === dependency.packageName,
    );
    return remaining === undefined || remaining.current === target.version
      ? []
      : [
          {
            kind: "manager.update.incomplete",
            manager: dependency.resolutionRoot.manager,
            project: dependency.project.path,
            packageName: dependency.packageName,
            expected: target.version,
            actual: remaining.current,
            message: `${dependency.packageName} in ${dependency.project.path} did not reach ${target.version}; the package manager reports ${remaining.current ?? "an unknown version"}.`,
          },
        ];
  });
}

export async function runDependencyUpdate<M extends PackageManager>(
  adapter: Pick<DependencyAdapter<M>, "inspect" | "apply">,
  resolutionRoot: DependencyResolutionRoot<M>,
  updates: readonly PlannedDependencyUpdate<M>[],
  packageNames: readonly PackageName[],
  executor: ProcessExecutor,
  before?: DependencyInspection<M>,
): Promise<DependencyUpdateRun<M>> {
  const request = { resolutionRoot, packageNames };
  const initial = before ?? (await adapter.inspect(request, executor));
  if (initial.abnormalities.length > 0) {
    return {
      planned: updates,
      before: initial,
      after: initial,
      abnormalities: initial.abnormalities,
    };
  }
  if (updates.length === 0) {
    return { planned: updates, before: initial, after: initial, abnormalities: [] };
  }
  const abnormalities = await adapter.apply({ resolutionRoot, updates }, executor);
  const after = await adapter.inspect(request, executor);
  return {
    planned: updates,
    before: initial,
    after,
    abnormalities: [
      ...abnormalities,
      ...after.abnormalities,
      ...(after.abnormalities.length === 0 ? incompleteUpdates(updates, after) : []),
    ],
  };
}
