import type {
  DependencyInventory,
  DependencyResolutionRoot,
  DependencySelection,
} from "../domain/dependency-update.ts";
import { err, ok, type Result } from "../domain/result.ts";

type DependencySelectionError = {
  readonly code: "selection.unknown";
  readonly message: string;
};

export function selectedResolutionRoots(
  inventory: DependencyInventory,
  selection: DependencySelection,
): Result<readonly DependencyResolutionRoot[], DependencySelectionError> {
  const projects = new Set(
    inventory.resolutionRoots.flatMap((root) => root.projects.map((p) => p.path)),
  );
  const managers = new Set(inventory.resolutionRoots.map((root) => root.manager));
  const unknown = [
    ...selection.projects.filter((project) => !projects.has(project)),
    ...selection.managers.filter((manager) => !managers.has(manager)),
  ];
  if (
    unknown.length > 0 &&
    !inventory.abnormalities.some(({ kind }) => kind === "inventory.failed")
  )
    return err({
      code: "selection.unknown",
      message: `No configured dependency project or manager matches: ${unknown.join(", ")}.`,
    });
  return ok(
    inventory.resolutionRoots.filter(
      (root) =>
        (selection.managers.length === 0 || selection.managers.includes(root.manager)) &&
        root.projects.some(
          (project) => selection.projects.length === 0 || selection.projects.includes(project.path),
        ),
    ),
  );
}
