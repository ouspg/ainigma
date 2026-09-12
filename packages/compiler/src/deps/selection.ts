import type {
  DependencyInventory,
  DependencyResolutionRoot,
  DependencySelection,
} from "../domain/dependency-update.ts";

export function selectedResolutionRoots(
  inventory: DependencyInventory,
  selection: DependencySelection,
): readonly DependencyResolutionRoot[] {
  return inventory.resolutionRoots.filter(
    (root) =>
      (selection.managers.length === 0 || selection.managers.includes(root.manager)) &&
      root.projects.some(
        (project) => selection.projects.length === 0 || selection.projects.includes(project.path),
      ),
  );
}
