import { readFile, stat } from "node:fs/promises";

import { exitCode, renderLine, type CliIo } from "../cli-library.ts";
import type { PublishTasksCommand, PublishTasksRequest } from "../domain/publish-tasks.ts";
import { err, ok, type Result } from "../domain/result.ts";
import { postgresFailure, publisherDatabaseClient } from "../publisher-database.ts";
import {
  taskPublicationFailure,
  bootstrapTaskResultSchema,
  bootstrapTaskDatabaseUrl,
  type BootstrapTaskFailure,
  type BootstrapTaskOutcome,
} from "./bootstrap-task.ts";
import { parseTaskContract, type ParsedTaskContract } from "./task-contract.ts";

const maxContractBytes = 1_048_576;

export type PublishTasksFailure = BootstrapTaskFailure;
export type PublishTasksOutcome = BootstrapTaskOutcome;
export type PublishTasksDatabase = (
  request: PublishTasksRequest,
  contract: ParsedTaskContract,
) => Promise<Result<PublishTasksOutcome, PublishTasksFailure>>;

// One PostgreSQL statement keeps release registration, task publication,
// and the offering's compare-and-swap in the same transaction.
export const publishTasksStatement = `with registered_release as materialized (
  select private.register_track_release($1::text, $2::text, $3::text, $4::text) as id
), publication as materialized (
  select private.publish_task_release(
    ($1::text || '-' || $5::text), registered_release.id, $6::jsonb, $7::uuid
  ) as task_count
  from registered_release
)
select registered_release.id as track_release_id,
       publication.task_count::integer as published_task_count
from registered_release cross join publication`;

export function publishTasksParameters(
  request: PublishTasksRequest,
  contract: ParsedTaskContract,
): unknown[] {
  const tasks = contract.tasks.map((task) => ({
    ...task,
    ...(request.submissionDeadline === null
      ? {}
      : { submission_deadline: request.submissionDeadline }),
  }));
  return [
    contract.trackKey,
    request.sourceCommit,
    request.sourceDigest,
    request.sourceArtifactRef,
    request.offeringKey,
    JSON.stringify(tasks),
    request.expectedReleaseId,
  ];
}

export function postgresPublishTasksDatabase(connectionString: string): PublishTasksDatabase {
  return async (request, contract) => {
    const client = publisherDatabaseClient(connectionString);
    try {
      await client.connect();
      const result = await client.query(
        publishTasksStatement,
        publishTasksParameters(request, contract),
      );
      const row = bootstrapTaskResultSchema.safeParse(result.rows[0]);
      if (!row.success) {
        return err({
          code: "task.database.rejected",
          message: "The database did not confirm the complete task release.",
        });
      }
      return ok(row.data);
    } catch (error) {
      return err(taskPublicationFailure(postgresFailure(error)));
    } finally {
      await client.end().catch(() => undefined);
    }
  };
}

export type PublishTasksCommandContext = Readonly<{
  io: CliIo;
  environment: Readonly<Record<string, string | undefined>>;
  database: PublishTasksDatabase | undefined;
}>;

export async function runPublishTasksCommand(
  command: PublishTasksCommand,
  context: PublishTasksCommandContext,
): Promise<number> {
  let source: string;
  try {
    const metadata = await stat(command.request.contractFile);
    if (!metadata.isFile() || metadata.size > maxContractBytes) {
      renderLine(context.io.err, "The contract must be a regular TOML file of at most 1 MiB.");
      return exitCode.usage;
    }
    source = await readFile(command.request.contractFile, "utf8");
    if (Buffer.byteLength(source, "utf8") > maxContractBytes) {
      renderLine(context.io.err, "The contract must be a regular TOML file of at most 1 MiB.");
      return exitCode.usage;
    }
  } catch (error) {
    renderLine(
      context.io.err,
      `Could not read task contract: ${error instanceof Error ? error.message : "unknown error"}`,
    );
    return exitCode.usage;
  }
  const contract = parseTaskContract(source);
  if (!contract.ok) {
    renderLine(context.io.err, contract.error.message);
    return exitCode.usage;
  }
  let database = context.database;
  if (database === undefined) {
    const url = bootstrapTaskDatabaseUrl(context.environment);
    if (!url.ok) {
      renderLine(context.io.err, url.error.message);
      return exitCode.usage;
    }
    database = postgresPublishTasksDatabase(url.value);
  }
  const outcome = await database(command.request, contract.value);
  if (!outcome.ok) {
    renderLine(context.io.err, outcome.error.message);
    return exitCode.failure;
  }
  renderLine(
    context.io.out,
    JSON.stringify(
      {
        track_key: contract.value.trackKey,
        offering_key: command.request.offeringKey,
        track_release_id: outcome.value.track_release_id,
        task_count: contract.value.tasks.length,
        newly_published_task_count: outcome.value.published_task_count,
        task_keys: contract.value.tasks.map((task) => task.task_key),
      },
      null,
      2,
    ),
  );
  return exitCode.success;
}
