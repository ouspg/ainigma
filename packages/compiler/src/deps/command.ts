import type {
  DependencyCommand,
  DependencyInspection,
  DependencyResolutionUpdate,
  DependencyUpdate,
  DependencyUpdateMode,
  ManagerFailure,
  ManagerOutput,
  PackageName,
  PackageManager,
  PlannedDependencyUpdate,
  ProcessExecutor,
} from "../domain/dependency-update.ts";
import type { CommandReporter } from "../reporting/command-reporter.ts";
import type { DebugLogger } from "../reporting/logger.ts";
import type { TerminalStyle } from "../reporting/terminal-style.ts";
import { inspectResolutionRoot, probeDependencyCandidate } from "./adapters.ts";
import { mapWithConcurrency } from "./concurrency.ts";
import { discoverDependencyInventory } from "./discovery.ts";
import { dependencyCheckReport, dependencyUpdateReport } from "./report.ts";
import { selectedResolutionRoots } from "./selection.ts";
import { runDependencyUpdate } from "./update.ts";
import { candidate } from "./versions.ts";

type Io = { readonly out: (text: string) => void; readonly err: (text: string) => void };
type DependencyCommandContext = {
  readonly repositoryRoot: string;
  readonly io: Io;
  readonly executor: ProcessExecutor;
  readonly logger: DebugLogger;
  readonly reporter: CommandReporter;
  readonly style: TerminalStyle;
  readonly confirmMajorUpdate: (update: PlannedDependencyUpdate) => Promise<boolean>;
};

const exitCode = { success: 0, failure: 1, usage: 2 } as const;
function write(
  context: DependencyCommandContext,
  destination: keyof Io,
  text: string,
  tone?: keyof TerminalStyle,
): void {
  context.io[destination](`${tone === undefined ? text : context.style[tone](text)}\n`);
}

function packageNames(mode: DependencyUpdateMode): readonly PackageName[] {
  return "packageNames" in mode ? mode.packageNames : [];
}

function plans<M extends PackageManager>(
  updates: readonly DependencyUpdate<M>[],
  kind: "compatible" | "major",
): readonly PlannedDependencyUpdate<M>[] {
  return updates.flatMap((dependency) => {
    const target = candidate(dependency, kind);
    return target === undefined ? [] : [{ dependency, target }];
  });
}

function plansFor<M extends PackageManager>(
  inspection: DependencyInspection<M>,
  includeCompatible: boolean,
  approvedMajors: readonly PlannedDependencyUpdate[],
): readonly PlannedDependencyUpdate<M>[] {
  const majors = plans(inspection.updates, "major").filter((plan) =>
    approvedMajors.some((approved) => samePlan(plan, approved)),
  );
  return [
    ...(includeCompatible
      ? plans(inspection.updates, "compatible").filter(
          (compatible) => !majors.some((major) => sameDependency(compatible, major)),
        )
      : []),
    ...majors,
  ];
}

function sameDependency(left: PlannedDependencyUpdate, right: PlannedDependencyUpdate): boolean {
  return (
    left.dependency.resolutionRoot.id === right.dependency.resolutionRoot.id &&
    left.dependency.project.path === right.dependency.project.path &&
    left.dependency.packageName === right.dependency.packageName
  );
}

function samePlan(left: PlannedDependencyUpdate, right: PlannedDependencyUpdate): boolean {
  return (
    sameDependency(left, right) &&
    left.target.kind === right.target.kind &&
    left.target.version === right.target.version
  );
}

function approvalKey({ dependency, target }: PlannedDependencyUpdate): string {
  const project = dependency.resolutionRoot.manager === "cargo" ? "*" : dependency.project.path;
  return JSON.stringify([
    dependency.resolutionRoot.id,
    project,
    dependency.packageName,
    target.version,
  ]);
}

function logFailures(logger: DebugLogger, failures: readonly ManagerFailure[]): void {
  for (const failure of failures) {
    logger.error(
      {
        kind: failure.kind,
        manager: failure.manager,
        ...(failure.kind === "manager.failed"
          ? { executable: failure.executable, exitCode: failure.exitCode }
          : {}),
      },
      failure.message,
    );
  }
}

async function runCheck(
  command: Extract<DependencyCommand, { readonly kind: "deps.check" }>,
  context: DependencyCommandContext,
): Promise<number> {
  const inventory = await discoverDependencyInventory(context.repositoryRoot, context.executor);
  const selected = selectedResolutionRoots(inventory, command.selection);
  if (!selected.ok) {
    write(context, "err", selected.error.message);
    return exitCode.usage;
  }
  const roots = selected.value;
  const inspected = await Promise.all(
    roots.map((root) =>
      inspectResolutionRoot(context.repositoryRoot, root, context.executor, [], "report"),
    ),
  );
  const inspections = inspected.map(({ resolutionRoot, inspection }) => ({
    resolutionRoot,
    inspection: {
      ...inspection,
      updates: inspection.updates.filter(
        (update) =>
          command.selection.projects.length === 0 ||
          command.selection.projects.includes(update.project.path),
      ),
    },
  }));
  const majorPlans = plans(
    inspections.flatMap(({ inspection }) => inspection.updates),
    "major",
  );
  let completed = 0;
  const probeRun =
    command.probeMajor && majorPlans.length > 0
      ? await mapWithConcurrency(
          majorPlans,
          3,
          (plan) => probeDependencyCandidate(context.repositoryRoot, plan, context.executor),
          (event) => {
            const { dependency, target } = event.value;
            const label = `${dependency.project.path}: ${dependency.packageName}@${target.version}`;
            context.reporter.report(
              event.kind === "work.started"
                ? {
                    kind: "operation.started",
                    operation: "Major-version probes",
                    label,
                    completed: event.index + 1,
                    total: event.total,
                  }
                : {
                    kind: "operation.completed",
                    operation: "Major-version probes",
                    label,
                    completed: (completed += 1),
                    total: event.total,
                    elapsedMilliseconds: event.elapsedMilliseconds,
                  },
            );
          },
        )
      : undefined;
  if (probeRun !== undefined) {
    context.reporter.report({
      kind: "operation.summary",
      operation: "Major-version probes",
      total: probeRun.summary.itemCount,
      concurrency: probeRun.summary.concurrency,
      elapsedMilliseconds: probeRun.summary.elapsedMilliseconds,
      workMilliseconds: probeRun.summary.workMilliseconds,
    });
  }
  const probes = probeRun?.results ?? [];
  const failures = inspections.flatMap(
    ({ inspection }): readonly ManagerFailure[] => inspection.abnormalities,
  );
  logFailures(context.logger, failures);
  if (command.output === "json") {
    const selectedRoots = roots.map((root) => ({
      ...root,
      projects: root.projects.filter(
        (project) =>
          command.selection.projects.length === 0 ||
          command.selection.projects.includes(project.path),
      ),
    }));
    write(
      context,
      "out",
      JSON.stringify(dependencyCheckReport(inventory, selectedRoots, inspections, probes)),
    );
  } else {
    renderInventory(inventory, context);
    for (const { inspection } of inspections) renderInspection(inspection, context);
    for (const probe of probes) renderProbe(probe, context);
    if (
      inventory.abnormalities.length === 0 &&
      inspections.every(
        ({ inspection }) =>
          inspection.updates.length +
            inspection.outputs.length +
            inspection.abnormalities.length ===
          0,
      )
    ) {
      write(
        context,
        "out",
        "No dependency updates available for the selected projects.",
        "success",
      );
    }
  }
  return inventory.abnormalities.length + failures.length === 0 &&
    probes.every((probe) => probe.kind !== "candidate.failed")
    ? exitCode.success
    : exitCode.failure;
}

async function runUpdate(
  command: Extract<DependencyCommand, { readonly kind: "deps.update" }>,
  context: DependencyCommandContext,
): Promise<number> {
  const inventory = await discoverDependencyInventory(context.repositoryRoot, context.executor);
  const selected = selectedResolutionRoots(inventory, { projects: [], managers: command.managers });
  if (!selected.ok) {
    write(context, "err", selected.error.message);
    return exitCode.usage;
  }
  const names = packageNames(command.mode);
  const roots = selected.value;
  const inspected = await Promise.all(
    roots.map((root) =>
      inspectResolutionRoot(context.repositoryRoot, root, context.executor, names, "update"),
    ),
  );
  const allUpdates: DependencyUpdate[] = [];
  for (const { inspection } of inspected) allUpdates.push(...inspection.updates);
  const majorPlans = plans(allUpdates, "major");
  let approvedMajors: readonly PlannedDependencyUpdate[] = [];
  if (command.mode.kind === "major.packages") {
    const available = new Set(majorPlans.map(({ dependency }) => dependency.packageName));
    const missing = command.mode.packageNames.filter((name) => !available.has(name));
    if (missing.length > 0) {
      write(context, "err", `No selected major update is available for: ${missing.join(", ")}.`);
      return exitCode.usage;
    }
    approvedMajors = majorPlans;
  } else if (command.mode.kind === "major.interactive") {
    const approved: PlannedDependencyUpdate[] = [];
    const decided = new Map<string, boolean>();
    for (const plan of majorPlans) {
      const key = approvalKey(plan);
      const accepted = decided.get(key) ?? (await context.confirmMajorUpdate(plan));
      decided.set(key, accepted);
      if (accepted) approved.push(plan);
    }
    approvedMajors = approved;
  }
  const includeCompatible = command.mode.kind !== "major.packages";
  const approved = inspected.flatMap(({ inspection }) =>
    plansFor(inspection, includeCompatible, approvedMajors),
  );
  context.logger.debug(
    { mode: command.mode.kind, plannedUpdateCount: approved.length },
    "Dependency update plan approved",
  );
  const relevant = inspected.filter(
    ({ inspection }) =>
      names.length === 0 ||
      inspection.updates.length > 0 ||
      inspection.abnormalities.length > 0 ||
      command.managers.length > 0,
  );
  const runs = await Promise.all(
    relevant.map(async (result): Promise<DependencyResolutionUpdate> => {
      if (result.kind === "unsupported") {
        return {
          kind: "unsupported",
          resolutionRoot: result.resolutionRoot,
          abnormalities: result.inspection.abnormalities,
        };
      }
      if (result.kind === "npm") {
        const run = await runDependencyUpdate(
          result.adapter,
          result.resolutionRoot,
          plansFor(result.inspection, includeCompatible, approvedMajors),
          names,
          context.executor,
          result.inspection,
        );
        return { kind: "supported", resolutionRoot: result.resolutionRoot, run };
      }
      const run = await runDependencyUpdate(
        result.adapter,
        result.resolutionRoot,
        plansFor(result.inspection, includeCompatible, approvedMajors),
        names,
        context.executor,
        result.inspection,
      );
      return { kind: "supported", resolutionRoot: result.resolutionRoot, run };
    }),
  );
  const failures = runs.flatMap((result): readonly ManagerFailure[] =>
    result.kind === "supported" ? result.run.abnormalities : result.abnormalities,
  );
  logFailures(context.logger, failures);
  if (command.output === "json") {
    write(context, "out", JSON.stringify(dependencyUpdateReport(inventory, runs)));
  } else {
    renderInventory(inventory, context);
    for (const result of runs) renderUpdateRun(result, context);
    if (runs.length === 0 && inventory.abnormalities.length === 0) {
      write(context, "out", "No dependency updates available for the selection.", "success");
    }
  }
  return inventory.abnormalities.length === 0 &&
    runs.every(
      (result) =>
        result.kind === "supported" &&
        result.run.after.abnormalities.length === 0 &&
        result.run.abnormalities.length === 0,
    )
    ? exitCode.success
    : exitCode.failure;
}

function renderInventory(
  inventory: Awaited<ReturnType<typeof discoverDependencyInventory>>,
  context: DependencyCommandContext,
): void {
  for (const abnormality of inventory.abnormalities)
    write(context, "err", abnormality.message, "failure");
  for (const definition of inventory.untracked) {
    write(
      context,
      "err",
      `Untracked dependency definition: ${definition.path} (${definition.manager})`,
      "warning",
    );
  }
  if (
    inventory.untracked.length === 0 &&
    !inventory.abnormalities.some(({ kind }) => kind === "inventory.failed")
  )
    write(context, "out", "No untracked dependency definitions.", "success");
}

function renderInspection(
  inspection: DependencyInspection,
  context: DependencyCommandContext,
): void {
  for (const update of inspection.updates) {
    const current = update.current ?? "unknown";
    const description =
      update.candidates.kind === "compatible"
        ? `${current} -> ${update.candidates.compatible} (compatible)`
        : update.candidates.kind === "major"
          ? `${current} -> ${current} (latest ${update.candidates.major}; major)`
          : update.candidates.kind === "compatible-and-major"
            ? `${current} -> ${update.candidates.compatible} (latest ${update.candidates.major}; major)`
            : `${current} (${update.candidates.reason})`;
    write(
      context,
      "out",
      `  ${update.project.path}: ${update.packageName} ${description}`,
      "warning",
    );
  }
  for (const abnormality of inspection.abnormalities)
    write(context, "err", abnormality.message, "failure");
  renderManagerOutputs(inspection.outputs, context);
}

function outputLabel(operation: ManagerOutput["operation"]): string {
  switch (operation) {
    case "manifest.update":
      return "Manifest update";
    case "lockfile.check":
      return "Lockfile dry run";
    case "lockfile.update":
      return "Lockfile update";
  }
}

function renderBlock(destination: keyof Io, text: string, context: DependencyCommandContext): void {
  for (const line of text.trimEnd().split("\n").filter(Boolean)) {
    write(context, destination, `  ${line}`);
  }
}

function renderManagerOutputs(
  outputs: readonly ManagerOutput[],
  context: DependencyCommandContext,
): void {
  for (const output of outputs) {
    write(
      context,
      "out",
      `${outputLabel(output.operation)} from ${output.manager} at ${output.cwd}:`,
      "progress",
    );
    if (output.stdout.trim().length > 0) renderBlock("out", output.stdout, context);
    if (output.stderr.trim().length > 0) renderBlock("err", output.stderr, context);
  }
}

function renderProbe(
  probe: Awaited<ReturnType<typeof probeDependencyCandidate>>,
  context: DependencyCommandContext,
): void {
  const label = `${probe.request.project.path}: ${probe.request.packageName}@${probe.request.candidateVersion}`;
  if (probe.kind === "candidate.resolvable") {
    write(context, "out", `  Probe ${label}: resolvable (${probe.verification})`, "success");
  } else if (probe.kind === "candidate.failed") {
    write(context, "err", `  Probe ${label}: ${probe.error.message}`, "failure");
  } else {
    const diagnostic =
      probe.diagnostic.kind === "manager"
        ? `: ${probe.diagnostic.code === undefined ? "" : `${probe.diagnostic.code} — `}${probe.diagnostic.summary}; use --json for manager details.`
        : "; use --json for complete manager diagnostics.";
    write(
      context,
      "out",
      `  Probe ${label}: rejected by ${probe.request.resolutionRoot.manager}${diagnostic}`,
      "warning",
    );
  }
}

function renderUpdateRun(
  result: DependencyResolutionUpdate,
  context: DependencyCommandContext,
): void {
  write(
    context,
    "out",
    `Resolution root: ${result.resolutionRoot.path} (${result.resolutionRoot.manager})`,
  );
  if (result.kind === "unsupported") {
    for (const { message } of result.abnormalities)
      write(
        context,
        "err",
        `Skipped ${result.resolutionRoot.manager} resolution root: ${message}`,
        "warning",
      );
    return;
  }
  const rootPlans = result.run.planned;
  if (
    rootPlans.length === 0 &&
    result.run.outputs.length === 0 &&
    result.run.abnormalities.length === 0
  )
    write(context, "out", "  No updates applied.", "success");
  for (const plan of rootPlans) {
    const incomplete =
      result.run.after.abnormalities.length > 0 ||
      result.run.abnormalities.some(
        (abnormality) =>
          abnormality.kind === "manager.update.incomplete" &&
          abnormality.project === plan.dependency.project.path &&
          abnormality.packageName === plan.dependency.packageName,
      );
    const text = `  ${incomplete ? "Update incomplete" : "Updated"} ${plan.dependency.project.path}: ${plan.dependency.packageName} ${plan.dependency.current ?? "unknown"} -> ${plan.target.version}`;
    write(context, "out", text, incomplete ? "warning" : "success");
  }
  for (const major of plans(result.run.before.updates, "major")) {
    if (!rootPlans.some((plan) => samePlan(plan, major))) {
      write(
        context,
        "out",
        `  Major update not applied ${major.dependency.project.path}: ${major.dependency.packageName} ${major.dependency.current ?? "unknown"} -> ${major.target.version}`,
        "warning",
      );
    }
  }
  renderManagerOutputs(result.run.outputs, context);
  for (const abnormality of result.run.abnormalities)
    write(context, "err", abnormality.message, "failure");
}

export function runDependencyCommand(
  command: DependencyCommand,
  context: DependencyCommandContext,
): Promise<number> {
  return command.kind === "deps.check" ? runCheck(command, context) : runUpdate(command, context);
}
