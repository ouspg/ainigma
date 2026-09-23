import { readFile, stat } from "node:fs/promises";

import { exitCode, renderLine, type CliIo } from "../cli-library.ts";
import type {
  PublishAssignmentsCommand,
  PublishAssignmentsRequest,
} from "../domain/publish-assignments.ts";
import { err, ok, type Result } from "../domain/result.ts";
import { postgresFailure, publisherDatabaseClient } from "../publisher-database.ts";
import {
  assignmentPublicationFailure,
  bootstrapAssignmentResultSchema,
  bootstrapAssignmentDatabaseUrl,
  type BootstrapAssignmentFailure,
  type BootstrapAssignmentOutcome,
} from "./bootstrap-assignment.ts";
import { parseAssignmentContract, type ParsedAssignmentContract } from "./assignment-contract.ts";

const maxContractBytes = 1_048_576;

export type PublishAssignmentsFailure = BootstrapAssignmentFailure;
export type PublishAssignmentsOutcome = BootstrapAssignmentOutcome;
export type PublishAssignmentsDatabase = (
  request: PublishAssignmentsRequest,
  contract: ParsedAssignmentContract,
) => Promise<Result<PublishAssignmentsOutcome, PublishAssignmentsFailure>>;

// One PostgreSQL statement keeps release registration, assignment publication,
// and the offering's compare-and-swap in the same transaction.
export const publishAssignmentsStatement = `with registered_release as materialized (
  select private.register_course_definition_release($1::text, $2::text, $3::text, $4::text) as id
), publication as materialized (
  select private.publish_assignment_release(
    ($1::text || '-' || $5::text), registered_release.id, $6::jsonb, $7::uuid
  ) as assignment_count
  from registered_release
)
select registered_release.id as course_definition_release_id,
       publication.assignment_count::integer as published_assignment_count
from registered_release cross join publication`;

export function publishAssignmentsParameters(
  request: PublishAssignmentsRequest,
  contract: ParsedAssignmentContract,
): unknown[] {
  const assignments = contract.assignments.map((assignment) => ({
    ...assignment,
    ...(request.submissionDeadline === null
      ? {}
      : { submission_deadline: request.submissionDeadline }),
  }));
  return [
    contract.courseDefinitionKey,
    request.sourceCommit,
    request.sourceDigest,
    request.sourceArtifactRef,
    request.offeringKey,
    JSON.stringify(assignments),
    request.expectedReleaseId,
  ];
}

export function postgresPublishAssignmentsDatabase(
  connectionString: string,
): PublishAssignmentsDatabase {
  return async (request, contract) => {
    const client = publisherDatabaseClient(connectionString);
    try {
      await client.connect();
      const result = await client.query(
        publishAssignmentsStatement,
        publishAssignmentsParameters(request, contract),
      );
      const row = bootstrapAssignmentResultSchema.safeParse(result.rows[0]);
      if (!row.success) {
        return err({
          code: "assignment.database.rejected",
          message: "The database did not confirm the complete assignment release.",
        });
      }
      return ok(row.data);
    } catch (error) {
      return err(assignmentPublicationFailure(postgresFailure(error)));
    } finally {
      await client.end().catch(() => undefined);
    }
  };
}

export type PublishAssignmentsCommandContext = Readonly<{
  io: CliIo;
  environment: Readonly<Record<string, string | undefined>>;
  database: PublishAssignmentsDatabase | undefined;
}>;

export async function runPublishAssignmentsCommand(
  command: PublishAssignmentsCommand,
  context: PublishAssignmentsCommandContext,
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
      `Could not read assignment contract: ${error instanceof Error ? error.message : "unknown error"}`,
    );
    return exitCode.usage;
  }
  const contract = parseAssignmentContract(source);
  if (!contract.ok) {
    renderLine(context.io.err, contract.error.message);
    return exitCode.usage;
  }
  let database = context.database;
  if (database === undefined) {
    const url = bootstrapAssignmentDatabaseUrl(context.environment);
    if (!url.ok) {
      renderLine(context.io.err, url.error.message);
      return exitCode.usage;
    }
    database = postgresPublishAssignmentsDatabase(url.value);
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
        course_definition_key: contract.value.courseDefinitionKey,
        offering_key: command.request.offeringKey,
        course_definition_release_id: outcome.value.course_definition_release_id,
        assignment_count: contract.value.assignments.length,
        newly_published_assignment_count: outcome.value.published_assignment_count,
        assignment_keys: contract.value.assignments.map((assignment) => assignment.assignment_key),
      },
      null,
      2,
    ),
  );
  return exitCode.success;
}
