import { createInterface } from "node:readline/promises";
import { fileURLToPath } from "node:url";

import { runDependencyCommand } from "./deps/command.ts";
import { runBootstrapAssignmentCommand } from "./course/command.ts";
import type { BootstrapAssignmentDatabase } from "./course/bootstrap-assignment.ts";
import {
  runPublishAssignmentsCommand,
  type PublishAssignmentsDatabase,
} from "./course/publish-assignments.ts";
import { processExecutor } from "./deps/process.ts";
import type { AinigmaCommand } from "./domain/command.ts";
import {
  logLevelSchema,
  type PlannedDependencyUpdate,
  type ProcessExecutor,
} from "./domain/dependency-update.ts";
import { runOfferingCommand } from "./offering/command.ts";
import type { OfferingDatabase } from "./offering/database.ts";
import { packageVersion, program } from "./program.ts";
import type { CommandReporter } from "./reporting/command-reporter.ts";
import { commandLogger, silentLogger, type DebugLogger } from "./reporting/logger.ts";
import { terminalStyle, type TerminalStyle } from "./reporting/terminal-style.ts";
import {
  defaultCliIo,
  exitCode,
  CliExit,
  renderLine,
  runCliProgram,
  type CliIo,
} from "./cli-library.ts";

export type { CliIo } from "./cli-library.ts";

type MajorUpdateConfirmer = (update: PlannedDependencyUpdate) => Promise<boolean>;
export type CliRuntime = {
  readonly executor: ProcessExecutor;
  readonly logger?: DebugLogger;
  readonly confirmMajorUpdate?: MajorUpdateConfirmer;
  /** Injected publisher database boundary; resolved from the environment when absent. */
  readonly database?: OfferingDatabase;
  /** Injected temporary assignment-publication boundary; resolved from the environment when absent. */
  readonly assignmentDatabase?: BootstrapAssignmentDatabase;
  /** Injected TOML assignment-release publication boundary. */
  readonly publishAssignmentsDatabase?: PublishAssignmentsDatabase;
};
type Runtime = Required<
  Omit<CliRuntime, "database" | "assignmentDatabase" | "publishAssignmentsDatabase">
> & {
  readonly database: OfferingDatabase | undefined;
  readonly assignmentDatabase: BootstrapAssignmentDatabase | undefined;
  readonly publishAssignmentsDatabase: PublishAssignmentsDatabase | undefined;
};

const repositoryRoot = fileURLToPath(new URL("../../../", import.meta.url));

function humanCommandReporter(io: CliIo, style: TerminalStyle): CommandReporter {
  const duration = (milliseconds: number): string => `${(milliseconds / 1_000).toFixed(1)}s`;
  return {
    report(event) {
      if (event.kind === "operation.summary") {
        const speedup =
          event.elapsedMilliseconds === 0 ? 0 : event.workMilliseconds / event.elapsedMilliseconds;
        renderLine(
          io.err,
          style.progress(
            `${event.operation}: ${event.total} checks in ${duration(event.elapsedMilliseconds)}; ${duration(event.workMilliseconds)} estimated sequential time; ${speedup.toFixed(1)}× observed speed-up (up to ${event.concurrency} concurrent).`,
          ),
        );
        return;
      }
      const status =
        event.kind === "operation.started"
          ? `started ${event.completed}/${event.total}`
          : `completed ${event.completed}/${event.total} in ${duration(event.elapsedMilliseconds)}`;
      renderLine(io.err, style.progress(`${event.operation}: ${status} — ${event.label}`));
    },
  };
}

async function confirmMajorUpdate({
  dependency,
  target,
}: PlannedDependencyUpdate): Promise<boolean> {
  if (process.stdin.isTTY !== true || process.stderr.isTTY !== true) return false;
  const scope =
    dependency.resolutionRoot.manager === "cargo"
      ? `Cargo workspace ${dependency.resolutionRoot.path}`
      : dependency.project.path;
  const prompt = createInterface({ input: process.stdin, output: process.stderr });
  try {
    const answer = await prompt.question(
      `Update ${scope}: ${dependency.packageName} ${dependency.current ?? "unknown"} -> ${target.version}? [y/N] `,
    );
    return ["y", "yes"].includes(answer.trim().toLowerCase());
  } finally {
    prompt.close();
  }
}

function runtimeFor(command: AinigmaCommand, runtime: CliRuntime | undefined, io: CliIo): Runtime {
  if (runtime !== undefined) {
    return {
      executor: runtime.executor,
      logger: runtime.logger ?? silentLogger,
      confirmMajorUpdate: runtime.confirmMajorUpdate ?? confirmMajorUpdate,
      database: runtime.database,
      assignmentDatabase: runtime.assignmentDatabase,
      publishAssignmentsDatabase: runtime.publishAssignmentsDatabase,
    };
  }
  const level =
    command.kind === "deps.check" || command.kind === "deps.update" ? command.logLevel : undefined;
  const environmentLevel = level === undefined ? process.env["AINIGMA_LOG_LEVEL"] : undefined;
  const parsedLevel =
    environmentLevel === undefined ? undefined : logLevelSchema.safeParse(environmentLevel);
  if (parsedLevel !== undefined && !parsedLevel.success) {
    renderLine(io.err, `Invalid AINIGMA_LOG_LEVEL: ${environmentLevel}.`);
    throw new CliExit(exitCode.usage);
  }
  const logger = commandLogger(level ?? parsedLevel?.data);
  return {
    executor: processExecutor(repositoryRoot, logger),
    logger,
    confirmMajorUpdate,
    database: undefined,
    assignmentDatabase: undefined,
    publishAssignmentsDatabase: undefined,
  };
}

function assertNever(value: never): never {
  throw new Error("Unhandled command", { cause: value });
}

async function execute(
  command: AinigmaCommand,
  io: CliIo,
  runtime: Runtime,
  reporter: CommandReporter,
  style: TerminalStyle,
): Promise<number> {
  if (command.kind === "deps.check" || command.kind === "deps.update") {
    return runDependencyCommand(command, {
      repositoryRoot,
      io,
      reporter,
      style,
      executor: runtime.executor,
      logger: runtime.logger,
      confirmMajorUpdate: runtime.confirmMajorUpdate,
    });
  }
  if (command.kind === "offering.create" || command.kind === "offering.create.invalid") {
    return runOfferingCommand(command, {
      io,
      environment: process.env,
      database: runtime.database,
    });
  }
  if (command.kind === "course.publish-bootstrap-assignment") {
    return runBootstrapAssignmentCommand(command, {
      io,
      environment: process.env,
      database: runtime.assignmentDatabase,
    });
  }
  if (command.kind === "course.publish-assignments") {
    return runPublishAssignmentsCommand(command, {
      io,
      environment: process.env,
      database: runtime.publishAssignmentsDatabase,
    });
  }
  switch (command.kind) {
    case "check": {
      const source = command.input.kind === "file" ? command.input.path : "stdin";
      renderLine(io.err, `ainigma course check (${source}): not implemented yet`);
      return exitCode.failure;
    }
    case "course.build":
    case "course.diff":
    case "course.test":
    case "inspect":
      renderLine(io.err, `ainigma ${command.kind}: not implemented yet`);
      return exitCode.failure;
    case "offering.archive":
      renderLine(io.err, "ainigma offering archive: not implemented yet");
      return exitCode.failure;
    default:
      return assertNever(command);
  }
}

export async function run(
  argv: readonly string[],
  io: CliIo = defaultCliIo,
  providedRuntime?: CliRuntime,
): Promise<number> {
  try {
    const command = runCliProgram(program, argv, io, {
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
    const runtime = runtimeFor(command, providedRuntime, io);
    return await execute(command, io, runtime, humanCommandReporter(io, style), style);
  } catch (error: unknown) {
    if (error instanceof CliExit) return error.code;
    throw error;
  }
}
