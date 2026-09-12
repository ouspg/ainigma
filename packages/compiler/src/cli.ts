import { runSync } from "@optique/run";
import { fileURLToPath } from "node:url";
import { createInterface } from "node:readline/promises";

import {
  dependencyAdapter,
  inspectResolutionRoot,
  probeDependencyCandidate,
} from "./deps/adapters.ts";
import { mapWithConcurrency } from "./deps/concurrency.ts";
import { discoverDependencyInventory } from "./deps/discovery.ts";
import { processExecutor } from "./deps/process.ts";
import { dependencyCheckReport, dependencyUpdateReport } from "./deps/report.ts";
import { selectedResolutionRoots } from "./deps/selection.ts";
import { runDependencyUpdate as runUpdateTransaction } from "./deps/update.ts";
import { hasMajorUpdate } from "./deps/versions.ts";
import { commandLogger, silentLogger, type DebugLogger } from "./reporting/logger.ts";
import { packageVersion, program } from "./program.ts";
import type { CommandReporter } from "./reporting/command-reporter.ts";
import { terminalStyle, type TerminalStyle } from "./reporting/terminal-style.ts";
import type { AinigmaCommand } from "./domain/command.ts";
import type {
  DependencyInspection,
  DependencyUpdateSelection,
  ManagerFailure,
  ProcessExecutor,
} from "./domain/dependency-update.ts";
import { majorUpdateSelection } from "./domain/dependency-update.ts";

export type CliIo = {
  readonly out: (text: string) => void;
  readonly err: (text: string) => void;
};

type MajorUpdateConfirmer = (update: DependencyInspection["updates"][number]) => Promise<boolean>;
export type CliRuntime = {
  readonly executor: ProcessExecutor;
  readonly logger?: DebugLogger;
  readonly confirmMajorUpdate?: MajorUpdateConfirmer;
};
type Runtime = Required<CliRuntime>;

function logManagerFailures(logger: DebugLogger, abnormalities: readonly ManagerFailure[]): void {
  for (const abnormality of abnormalities) {
    logger.error(
      {
        kind: abnormality.kind,
        manager: abnormality.manager,
        ...(abnormality.kind === "manager.failed"
          ? { executable: abnormality.executable, exitCode: abnormality.exitCode }
          : {}),
      },
      abnormality.message,
    );
  }
}

const exitCode = {
  success: 0,
  failure: 1,
  usage: 2,
} as const;

const defaultIo: CliIo = {
  out: (text) => process.stdout.write(text),
  err: (text) => process.stderr.write(text),
};

class CliExit extends Error {
  public readonly code: number;

  public constructor(code: number) {
    super(`CLI exited with code ${code}.`);
    this.code = code;
  }
}

function renderLine(write: (text: string) => void, text: string): void {
  write(`${text}\n`);
}

function formatDuration(milliseconds: number): string {
  return `${(milliseconds / 1_000).toFixed(1)}s`;
}

function humanCommandReporter(io: CliIo, style: TerminalStyle): CommandReporter {
  return {
    report(event) {
      switch (event.kind) {
        case "operation.started":
          renderLine(
            io.err,
            style.progress(
              `${event.operation}: started ${event.completed}/${event.total} — ${event.label}`,
            ),
          );
          return;
        case "operation.completed":
          renderLine(
            io.err,
            style.progress(
              `${event.operation}: completed ${event.completed}/${event.total} in ${formatDuration(event.elapsedMilliseconds)} — ${event.label}`,
            ),
          );
          return;
        case "operation.summary": {
          const speedup =
            event.elapsedMilliseconds === 0
              ? 0
              : event.workMilliseconds / event.elapsedMilliseconds;
          renderLine(
            io.err,
            style.progress(
              `${event.operation}: ${event.total} checks in ${formatDuration(event.elapsedMilliseconds)}; ${formatDuration(event.workMilliseconds)} estimated sequential time; ${speedup.toFixed(1)}× observed speed-up (up to ${event.concurrency} concurrent).`,
            ),
          );
          return;
        }
      }
    },
  };
}

function assertNever(value: never): never {
  throw new Error(`Unhandled command: ${JSON.stringify(value)}`);
}

async function runCheck(
  commandValue: Extract<AinigmaCommand, { kind: "check" }>,
  io: CliIo,
): Promise<number> {
  const source = commandValue.input.kind === "file" ? commandValue.input.path : "stdin";
  renderLine(io.err, `ainigma course check (${source}): not implemented yet`);
  return exitCode.failure;
}

const repositoryRoot = fileURLToPath(new URL("../../../", import.meta.url));
async function confirmMajorUpdate(
  update: DependencyInspection["updates"][number],
): Promise<boolean> {
  if (process.stdin.isTTY !== true || process.stderr.isTTY !== true) return false;
  const prompt = createInterface({ input: process.stdin, output: process.stderr });
  try {
    const answer = await prompt.question(
      `Update ${update.project.path}: ${update.packageName} ${update.versions.current ?? "unknown"} -> ${update.versions.latest ?? "unknown"}? [y/N] `,
    );
    return answer.trim().toLowerCase() === "y" || answer.trim().toLowerCase() === "yes";
  } finally {
    prompt.close();
  }
}

function runtimeFor(commandValue: AinigmaCommand, runtime: CliRuntime | undefined): Runtime {
  if (runtime !== undefined)
    return {
      ...runtime,
      logger: runtime.logger ?? silentLogger,
      confirmMajorUpdate: runtime.confirmMajorUpdate ?? confirmMajorUpdate,
    };
  const logLevel =
    commandValue.kind === "deps.check" || commandValue.kind === "deps.update"
      ? commandValue.logLevel
      : undefined;
  const logger = commandLogger(logLevel ?? process.env["AINIGMA_LOG_LEVEL"]);
  return {
    executor: processExecutor(repositoryRoot, logger),
    logger,
    confirmMajorUpdate,
  };
}

async function runDependencyCheck(
  commandValue: Extract<AinigmaCommand, { kind: "deps.check" }>,
  io: CliIo,
  runtime: Runtime,
  reporter: CommandReporter,
  style: TerminalStyle,
): Promise<number> {
  const inventory = await discoverDependencyInventory(repositoryRoot);
  const selectedRoots = selectedResolutionRoots(inventory, commandValue.selection);
  runtime.logger.debug(
    {
      command: commandValue.kind,
      selectedResolutionRootIds: selectedRoots.map((root) => root.id),
      untrackedDefinitionCount: inventory.untracked.length,
      inventoryAbnormalityCount: inventory.abnormalities.length,
    },
    "Dependency inventory discovered",
  );
  const resolutionRoots = selectedRoots.flatMap((resolutionRoot) => {
    const projects = resolutionRoot.projects.filter(
      (project) =>
        commandValue.selection.projects.length === 0 ||
        commandValue.selection.projects.includes(project.path),
    );
    return projects.length === 0 ? [] : [{ ...resolutionRoot, projects }];
  });
  const inspections = (
    await Promise.all(
      selectedRoots.map((resolutionRoot) =>
        inspectResolutionRoot(repositoryRoot, resolutionRoot, runtime.executor),
      ),
    )
  ).map((inspection) => ({
    ...inspection,
    updates: inspection.updates.filter(
      (update) =>
        commandValue.selection.projects.length === 0 ||
        commandValue.selection.projects.includes(update.project.path),
    ),
  }));
  const majorUpdates = inspections.flatMap((inspection) =>
    inspection.updates.filter((update) => hasMajorUpdate(update.versions)),
  );
  runtime.logger.debug(
    {
      command: commandValue.kind,
      updateCount: inspections.reduce((count, inspection) => count + inspection.updates.length, 0),
      managerAbnormalityCount: inspections.reduce(
        (count, inspection) => count + inspection.abnormalities.length,
        0,
      ),
      majorUpdateCount: majorUpdates.length,
    },
    "Dependency inspection completed",
  );
  logManagerFailures(
    runtime.logger,
    inspections.flatMap((inspection) => inspection.abnormalities),
  );
  let completedProbes = 0;
  const probeRun =
    commandValue.probeMajor && majorUpdates.length > 0
      ? await mapWithConcurrency(
          majorUpdates,
          3,
          (update) => probeDependencyCandidate(repositoryRoot, update, runtime.executor),
          (event) => {
            const update = event.value;
            const label = `${update.project.path}: ${update.packageName}@${update.versions.latest ?? "unknown"}`;
            const operation = "Major-version probes";
            if (event.kind === "work.started") {
              reporter.report({
                kind: "operation.started",
                operation,
                label,
                completed: event.index + 1,
                total: event.total,
              });
              return;
            }
            reporter.report({
              kind: "operation.completed",
              operation,
              label,
              completed: (completedProbes += 1),
              total: event.total,
              elapsedMilliseconds: event.elapsedMilliseconds,
            });
          },
        )
      : undefined;
  if (probeRun !== undefined) {
    reporter.report({
      kind: "operation.summary",
      operation: "Major-version probes",
      total: probeRun.summary.itemCount,
      concurrency: probeRun.summary.concurrency,
      elapsedMilliseconds: probeRun.summary.elapsedMilliseconds,
      workMilliseconds: probeRun.summary.workMilliseconds,
    });
  }
  const probes = probeRun?.results ?? [];
  if (commandValue.output === "json") {
    renderLine(
      io.out,
      JSON.stringify(
        dependencyCheckReport(inventory, resolutionRoots, selectedRoots, inspections, probes),
      ),
    );
    return inventory.abnormalities.length === 0 &&
      inspections.every((inspection) => inspection.abnormalities.length === 0) &&
      probes.every((probe) => probe.kind !== "candidate.failed")
      ? exitCode.success
      : exitCode.failure;
  }

  for (const abnormality of inventory.abnormalities) {
    renderLine(io.err, style.failure(abnormality.message));
  }
  for (const definition of inventory.untracked) {
    renderLine(
      io.err,
      style.warning(`Untracked dependency definition: ${definition.path} (${definition.manager})`),
    );
  }
  for (const inspection of inspections) {
    for (const update of inspection.updates) {
      renderLine(
        io.out,
        style.warning(
          `  ${update.project.path}: ${update.packageName} ${update.versions.current ?? "unknown"} -> ${update.versions.wanted ?? "unknown"} (latest ${update.versions.latest ?? "unknown"}; ${update.classification})`,
        ),
      );
    }
    for (const abnormality of inspection.abnormalities) {
      renderLine(io.err, style.failure(abnormality.message));
    }
  }
  for (const probe of probes) {
    const label = `${probe.request.project.path}: ${probe.request.packageName}@${probe.request.candidateVersion}`;
    switch (probe.kind) {
      case "candidate.resolvable":
        renderLine(io.out, style.success(`  Probe ${label}: resolvable (${probe.verification})`));
        break;
      case "candidate.rejected":
        renderLine(
          io.out,
          style.warning(
            `  Probe ${label}: rejected by ${probe.request.resolutionRoot.manager}${probe.diagnostic.kind === "manager" ? `${probe.diagnostic.code === undefined ? "" : ` (${probe.diagnostic.code})`}: ${probe.diagnostic.summary}` : "; use --json for complete manager diagnostics."}`,
          ),
        );
        if (probe.diagnostic.kind === "manager" && probe.diagnostic.detail !== undefined) {
          for (const line of probe.diagnostic.detail.split("\n")) {
            renderLine(io.out, style.warning(`    ${line}`));
          }
        }
        break;
      case "candidate.failed":
        renderLine(io.err, style.failure(`  Probe ${label}: ${probe.error.message}`));
        break;
    }
  }
  if (inventory.untracked.length === 0) {
    renderLine(io.out, style.success("No untracked dependency definitions."));
  }
  if (
    inspections.every(
      (inspection) => inspection.updates.length === 0 && inspection.abnormalities.length === 0,
    )
  ) {
    renderLine(io.out, style.success("No dependency updates available for the selected projects."));
  }
  return inventory.abnormalities.length === 0 &&
    inspections.every((inspection) => inspection.abnormalities.length === 0) &&
    probes.every((probe) => probe.kind !== "candidate.failed")
    ? exitCode.success
    : exitCode.failure;
}

async function runDependencyUpdate(
  commandValue: Extract<AinigmaCommand, { kind: "deps.update" }>,
  io: CliIo,
  runtime: Runtime,
  style: TerminalStyle,
): Promise<number> {
  const inventory = await discoverDependencyInventory(repositoryRoot);
  const resolutionRoots = selectedResolutionRoots(inventory, commandValue.selection);
  runtime.logger.debug(
    {
      command: commandValue.kind,
      selectedResolutionRootIds: resolutionRoots.map((root) => root.id),
      untrackedDefinitionCount: inventory.untracked.length,
      inventoryAbnormalityCount: inventory.abnormalities.length,
    },
    "Dependency inventory discovered",
  );
  const inspected = await Promise.all(
    resolutionRoots.map(async (resolutionRoot) => ({
      resolutionRoot,
      inspection: await inspectResolutionRoot(
        repositoryRoot,
        resolutionRoot,
        runtime.executor,
        commandValue.packageNames,
      ),
    })),
  );
  const majorUpdates = inspected.flatMap(({ inspection }) =>
    inspection.updates.filter((update) => hasMajorUpdate(update.versions)),
  );
  let approvedMajorUpdates: readonly DependencyUpdateSelection[];
  if (commandValue.majorUpdateApproval.kind === "packages") {
    const packageNames = commandValue.majorUpdateApproval.packageNames;
    const available = new Set(majorUpdates.map((update) => update.packageName));
    const unknown = packageNames.filter((packageName) => !available.has(packageName));
    if (unknown.length > 0) {
      renderLine(io.err, `No selected major update is available for: ${unknown.join(", ")}.`);
      return exitCode.usage;
    }
    approvedMajorUpdates = majorUpdates
      .filter((update) => packageNames.includes(update.packageName))
      .map(majorUpdateSelection);
  } else if (commandValue.majorUpdateApproval.kind === "interactive") {
    const approved: DependencyUpdateSelection[] = [];
    for (const update of majorUpdates) {
      if (await runtime.confirmMajorUpdate(update)) approved.push(majorUpdateSelection(update));
    }
    approvedMajorUpdates = approved;
  } else {
    approvedMajorUpdates = [];
  }
  runtime.logger.debug(
    {
      compatibleUpdateCount: inspected.reduce(
        (count, result) =>
          count +
          result.inspection.updates.filter((update) => update.classification === "compatible")
            .length,
        0,
      ),
      approvedMajorUpdates,
    },
    "Dependency update plan approved",
  );
  const rootsToUpdate =
    commandValue.packageNames.length === 0
      ? inspected
      : inspected.filter(({ inspection }) => inspection.updates.length > 0);
  const runs = await Promise.all(
    rootsToUpdate.map(async ({ resolutionRoot, inspection }) => {
      const adapter = dependencyAdapter(repositoryRoot, resolutionRoot);
      if (adapter === undefined) {
        return {
          resolutionRoot,
          abnormalities: [`Dependency updates are not implemented for ${resolutionRoot.manager}.`],
        };
      }
      const run = await runUpdateTransaction(
        adapter,
        resolutionRoot,
        {
          includeCompatible: commandValue.majorUpdateApproval.kind !== "packages",
          approvedMajorUpdates,
        },
        commandValue.packageNames,
        runtime.executor,
        inspection,
      );
      return { resolutionRoot, run };
    }),
  );
  logManagerFailures(
    runtime.logger,
    runs.flatMap((result) => ("run" in result ? result.run.abnormalities : [])),
  );
  if (commandValue.output === "json") {
    renderLine(io.out, JSON.stringify(dependencyUpdateReport(inventory, runs)));
  } else {
    for (const result of runs) {
      renderLine(
        io.out,
        `Resolution root: ${result.resolutionRoot.path} (${result.resolutionRoot.manager})`,
      );
      if ("run" in result) {
        const completed = result.run.abnormalities.length === 0;
        const compatibleUpdates = result.run.before.updates.filter(
          (update) => update.classification === "compatible",
        );
        const majorUpdates = result.run.before.updates.filter((update) =>
          hasMajorUpdate(update.versions),
        );
        if (result.run.abnormalities.length === 0 && compatibleUpdates.length === 0) {
          renderLine(io.out, style.success("  No compatible updates applied."));
        }
        for (const update of compatibleUpdates) {
          const after = result.run.after.updates.find(
            (candidate) =>
              candidate.project.path === update.project.path &&
              candidate.packageName === update.packageName,
          );
          const actual = after?.versions.current ?? update.versions.wanted ?? "unknown";
          renderLine(
            io.out,
            completed
              ? style.success(
                  `  Updated ${update.project.path}: ${update.packageName} ${update.versions.current ?? "unknown"} -> ${actual}`,
                )
              : style.warning(
                  `  Update incomplete ${update.project.path}: ${update.packageName} ${update.versions.current ?? "unknown"} -> ${update.versions.wanted ?? "unknown"}`,
                ),
          );
        }
        for (const update of majorUpdates) {
          const wasApproved = approvedMajorUpdates.some(
            (selection) =>
              selection.resolutionRootId === update.resolutionRoot.id &&
              selection.projectPath === update.project.path &&
              selection.packageName === update.packageName &&
              selection.candidateVersion === update.versions.latest,
          );
          renderLine(
            io.out,
            wasApproved && completed
              ? style.success(
                  `  Updated ${update.project.path}: ${update.packageName} ${update.versions.current ?? "unknown"} -> ${update.versions.latest ?? "unknown"}`,
                )
              : style.warning(
                  wasApproved
                    ? `  Update incomplete ${update.project.path}: ${update.packageName} ${update.versions.current ?? "unknown"} -> ${update.versions.latest ?? "unknown"}`
                    : `  Major update not applied ${update.project.path}: ${update.packageName} ${update.versions.current ?? "unknown"} -> ${update.versions.latest ?? "unknown"}`,
                ),
          );
        }
        for (const abnormality of result.run.abnormalities) {
          renderLine(io.err, abnormality.message);
        }
      } else {
        for (const abnormality of result.abnormalities) {
          renderLine(
            io.err,
            style.warning(
              `Skipped ${result.resolutionRoot.manager} resolution root: ${abnormality}`,
            ),
          );
        }
      }
    }
  }
  return inventory.abnormalities.length === 0 &&
    runs.every((result) => "run" in result && result.run.abnormalities.length === 0)
    ? exitCode.success
    : exitCode.failure;
}

async function execute(
  commandValue: AinigmaCommand,
  io: CliIo,
  runtime: Runtime,
  reporter: CommandReporter,
  style: TerminalStyle,
): Promise<number> {
  switch (commandValue.kind) {
    case "check":
      return runCheck(commandValue, io);
    case "deps.check":
      return runDependencyCheck(commandValue, io, runtime, reporter, style);
    case "deps.update":
      return runDependencyUpdate(commandValue, io, runtime, style);
    case "course.build":
    case "course.diff":
    case "course.test":
    case "course.publish":
    case "inspect":
      renderLine(io.err, `ainigma ${commandValue.kind}: not implemented yet`);
      return exitCode.failure;
    default:
      return assertNever(commandValue);
  }
}

export async function run(
  argv: readonly string[],
  io: CliIo = defaultIo,
  runtime?: CliRuntime,
): Promise<number> {
  try {
    const commandValue = runSync(program, {
      args: argv,
      stdout: (text) => renderLine(io.out, text),
      stderr: (text) => renderLine(io.err, text),
      onExit: (code): never => {
        throw new CliExit(code);
      },
      colors: false,
      help: "both",
      version: packageVersion,
      completion: "both",
      errorExitCode: exitCode.usage,
      showChoices: true,
      showDefault: true,
      commandList: "top-level",
    });
    const style = terminalStyle({
      isTerminal: process.stderr.isTTY === true,
      noColor: process.env["NO_COLOR"],
      forceColor: process.env["FORCE_COLOR"],
    });
    return await execute(
      commandValue,
      io,
      runtimeFor(commandValue, runtime),
      humanCommandReporter(io, style),
      style,
    );
  } catch (error: unknown) {
    if (error instanceof CliExit) {
      return error.code;
    }
    throw error;
  }
}
