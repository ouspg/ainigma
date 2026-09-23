import { exitCode, renderLine, type CliIo } from "../cli-library.ts";
import type { BootstrapAssignmentCommand } from "../domain/bootstrap-assignment.ts";
import {
  bootstrapAssignmentDatabaseUrl,
  postgresBootstrapAssignmentDatabase,
  type BootstrapAssignmentDatabase,
  type BootstrapAssignmentFailureCode,
  type BootstrapAssignmentOutcome,
} from "./bootstrap-assignment.ts";

export type BootstrapAssignmentCommandContext = Readonly<{
  readonly io: CliIo;
  readonly environment: Readonly<Record<string, string | undefined>>;
  readonly database: BootstrapAssignmentDatabase | undefined;
}>;

const exitCodeByFailureCode = {
  "assignment.database.not_configured": exitCode.usage,
  "assignment.database.unreachable": exitCode.failure,
  "assignment.database.denied": exitCode.failure,
  "assignment.database.rejected": exitCode.failure,
  "assignment.offering.unknown": exitCode.failure,
  "assignment.offering.archived": exitCode.failure,
  "assignment.release.conflict": exitCode.failure,
  "assignment.contract.conflict": exitCode.failure,
} as const satisfies Record<BootstrapAssignmentFailureCode, number>;

export function bootstrapAssignmentReport(
  outcome: BootstrapAssignmentOutcome,
  command: BootstrapAssignmentCommand,
): Readonly<Record<string, unknown>> {
  return {
    offering_key: command.request.offeringKey,
    assignment_key: command.request.assignmentKey,
    assignment_version: command.request.assignmentVersion,
    required_worker_capability: "bootstrap-instance",
    course_definition_release_id: outcome.course_definition_release_id,
    published_assignment_count: outcome.published_assignment_count,
  };
}

export async function runBootstrapAssignmentCommand(
  command: BootstrapAssignmentCommand,
  context: BootstrapAssignmentCommandContext,
): Promise<number> {
  let database = context.database;
  if (database === undefined) {
    const url = bootstrapAssignmentDatabaseUrl(context.environment);
    if (!url.ok) {
      renderLine(context.io.err, url.error.message);
      return exitCodeByFailureCode[url.error.code];
    }
    database = postgresBootstrapAssignmentDatabase(url.value);
  }

  const outcome = await database(command.request);
  if (!outcome.ok) {
    renderLine(context.io.err, outcome.error.message);
    return exitCodeByFailureCode[outcome.error.code];
  }

  renderLine(
    context.io.out,
    JSON.stringify(bootstrapAssignmentReport(outcome.value, command), null, 2),
  );
  renderLine(
    context.io.err,
    "The assignment is available. Learners still start it through request_assignment_generation; artifact-builder and instance workers must advertise the bootstrap-instance capability, and instance capacity must already be configured.",
  );
  return exitCode.success;
}
