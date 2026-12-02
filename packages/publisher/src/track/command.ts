import { exitCode, renderLine, type CliIo } from "../cli-library.ts";
import type { BootstrapTaskCommand } from "../domain/bootstrap-task.ts";
import {
  bootstrapTaskDatabaseUrl,
  postgresBootstrapTaskDatabase,
  type BootstrapTaskDatabase,
  type BootstrapTaskFailureCode,
  type BootstrapTaskOutcome,
} from "./bootstrap-task.ts";

export type BootstrapTaskCommandContext = Readonly<{
  readonly io: CliIo;
  readonly environment: Readonly<Record<string, string | undefined>>;
  readonly database: BootstrapTaskDatabase | undefined;
}>;

const exitCodeByFailureCode = {
  "task.database.not_configured": exitCode.usage,
  "task.database.unreachable": exitCode.failure,
  "task.database.denied": exitCode.failure,
  "task.database.rejected": exitCode.failure,
  "task.offering.unknown": exitCode.failure,
  "task.offering.archived": exitCode.failure,
  "task.release.conflict": exitCode.failure,
  "task.contract.conflict": exitCode.failure,
} as const satisfies Record<BootstrapTaskFailureCode, number>;

export function bootstrapTaskReport(
  outcome: BootstrapTaskOutcome,
  command: BootstrapTaskCommand,
): Readonly<Record<string, unknown>> {
  return {
    offering_key: command.request.offeringKey,
    task_key: command.request.taskKey,
    task_version: command.request.taskVersion,
    required_worker_capability: "bootstrap-instance",
    track_release_id: outcome.track_release_id,
    published_task_count: outcome.published_task_count,
  };
}

export async function runBootstrapTaskCommand(
  command: BootstrapTaskCommand,
  context: BootstrapTaskCommandContext,
): Promise<number> {
  let database = context.database;
  if (database === undefined) {
    const url = bootstrapTaskDatabaseUrl(context.environment);
    if (!url.ok) {
      renderLine(context.io.err, url.error.message);
      return exitCodeByFailureCode[url.error.code];
    }
    database = postgresBootstrapTaskDatabase(url.value);
  }

  const outcome = await database(command.request);
  if (!outcome.ok) {
    renderLine(context.io.err, outcome.error.message);
    return exitCodeByFailureCode[outcome.error.code];
  }

  renderLine(context.io.out, JSON.stringify(bootstrapTaskReport(outcome.value, command), null, 2));
  renderLine(
    context.io.err,
    "The task is available. Participants still start it through request_task_generation; artifact-builder and instance workers must advertise the bootstrap-instance capability, and instance capacity must already be configured.",
  );
  return exitCode.success;
}
