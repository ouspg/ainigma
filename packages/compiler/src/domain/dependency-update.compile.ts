import type {
  DependencyAdapter,
  DependencyDefinition,
  DependencyResolutionRoot,
  DependencyUpdateMode,
  DependencyUpdate,
  ManagerFailure,
  PlannedDependencyUpdate,
  ProcessExecutor,
} from "./dependency-update.ts";

declare const cargoRoot: DependencyResolutionRoot<"cargo">;
declare const npmAdapter: DependencyAdapter<"npm">;
declare const cargoAdapter: DependencyAdapter<"cargo">;
declare const npmUpdate: DependencyUpdate<"npm">;
declare const npmPlan: PlannedDependencyUpdate<"npm">;
declare const executor: ProcessExecutor;

void npmAdapter.inspect(
  {
    // @ts-expect-error -- an npm adapter cannot inspect a Cargo resolution root.
    resolutionRoot: cargoRoot,
    packageNames: [],
    intent: "report",
  },
  executor,
);

// @ts-expect-error -- an update plan must contain an exact target candidate.
const missingTarget: PlannedDependencyUpdate<"npm"> = { dependency: npmUpdate };
void missingTarget;

// @ts-expect-error -- Cargo cannot apply an npm update plan.
void cargoAdapter.apply({ resolutionRoot: cargoRoot, updates: [npmPlan] }, executor);

// @ts-expect-error -- configured projects are immutable domain data.
cargoRoot.projects.push(cargoRoot.projects[0]);

// @ts-expect-error -- package-scoped modes require at least one validated package name.
const emptyPackageScope: DependencyUpdateMode = { kind: "major.packages", packageNames: [] };

const contradictoryScope: DependencyUpdateMode = {
  kind: "compatible.all",
  // @ts-expect-error -- an all-packages mode cannot carry a hidden package scope.
  packageNames: [],
};

const mismatchedFailure: ManagerFailure<"npm"> = {
  kind: "manager.capability.unavailable",
  // @ts-expect-error -- an npm failure cannot identify Cargo as its manager.
  manager: "cargo",
  capability: "inspect",
  message: "invalid fixture",
};

const mismatchedDefinition: DependencyDefinition<"npm"> = {
  path: cargoRoot.path,
  manager: "npm",
  // @ts-expect-error -- an npm definition cannot carry a Cargo definition kind.
  kind: "cargo.manifest",
};

void emptyPackageScope;
void contradictoryScope;
void mismatchedFailure;
void mismatchedDefinition;
