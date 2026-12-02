import { z } from "zod";

import { trackReleaseIdSchema, type BootstrapTaskRequest } from "../domain/bootstrap-task.ts";
import { err, ok, type Result } from "../domain/result.ts";
import {
  postgresFailure,
  publisherDatabaseClient,
  publisherDatabaseUrl,
} from "../publisher-database.ts";

export const bootstrapTaskResultSchema = z.strictObject({
  track_release_id: trackReleaseIdSchema,
  published_task_count: z.number().int().nonnegative(),
});

export type BootstrapTaskOutcome = z.output<typeof bootstrapTaskResultSchema>;

export type BootstrapTaskFailureCode =
  | "task.database.not_configured"
  | "task.database.unreachable"
  | "task.database.denied"
  | "task.database.rejected"
  | "task.offering.unknown"
  | "task.offering.archived"
  | "task.release.conflict"
  | "task.contract.conflict";

export type BootstrapTaskFailure = Readonly<{
  readonly code: BootstrapTaskFailureCode;
  readonly message: string;
}>;

export type BootstrapTaskDatabase = (
  request: BootstrapTaskRequest,
) => Promise<Result<BootstrapTaskOutcome, BootstrapTaskFailure>>;

export const bootstrapTaskStatement = `with registered_release as materialized (
  select private.register_track_release(
    $2::text,
    $7::text,
    $8::text,
    $9::text
  ) as id
), publication as materialized (
  select private.publish_task_release(
    ($2::text || '-' || $1::text),
    registered_release.id,
    jsonb_build_array(jsonb_build_object(
      'task_key', $3::text,
      'task_version', $4::text,
      'backend', 'instance',
      'points', jsonb_build_object('numerator', 0, 'denominator', 1),
      'category_key', $5::text,
      'submission_deadline', $6::timestamptz,
      'required_capabilities', jsonb_build_array('bootstrap-instance'),
      'required_labels', jsonb_build_object(),
      'content_digest', $8::text,
      'stages', jsonb_build_array(jsonb_build_object(
        'stage_key', 'started',
        'stage_type', 'bookmark',
        'weight', 0,
        'is_required', false
      ))
    )),
    $10::uuid
  ) as task_count
  from registered_release
)
select registered_release.id as track_release_id,
       publication.task_count::integer as published_task_count
from registered_release
cross join publication`;

export function bootstrapTaskParameters(
  request: BootstrapTaskRequest,
): [
  BootstrapTaskRequest["offeringKey"],
  BootstrapTaskRequest["trackKey"],
  BootstrapTaskRequest["taskKey"],
  BootstrapTaskRequest["taskVersion"],
  BootstrapTaskRequest["categoryKey"],
  BootstrapTaskRequest["submissionDeadline"],
  BootstrapTaskRequest["sourceCommit"],
  BootstrapTaskRequest["sourceDigest"],
  BootstrapTaskRequest["sourceArtifactRef"],
  BootstrapTaskRequest["expectedReleaseId"],
] {
  return [
    request.offeringKey,
    request.trackKey,
    request.taskKey,
    request.taskVersion,
    request.categoryKey,
    request.submissionDeadline,
    request.sourceCommit,
    request.sourceDigest,
    request.sourceArtifactRef,
    request.expectedReleaseId,
  ];
}

export function taskPublicationFailure(error: {
  readonly code?: string | undefined;
  readonly message: string;
}): BootstrapTaskFailure {
  if (error.code === undefined) {
    return {
      code: "task.database.unreachable",
      message: `Could not reach the database: ${error.message}`,
    };
  }
  if (error.code === "42501") {
    return {
      code: "task.database.denied",
      message:
        "The connection role may not publish tasks. Connect with a role that inherits ainigma_publisher.",
    };
  }
  if (error.code === "PT404" && error.message === "offering_not_found") {
    return {
      code: "task.offering.unknown",
      message: "No offering matches --offering.",
    };
  }
  if (error.code === "PT409" && error.message === "offering_archived") {
    return {
      code: "task.offering.archived",
      message: "Archived offerings cannot publish tasks.",
    };
  }
  if (
    error.code === "PT409" &&
    ["track_release_changed", "release_task_set_published"].includes(error.message)
  ) {
    return {
      code: "task.release.conflict",
      message: `The offering or immutable release changed concurrently: ${error.message}.`,
    };
  }
  if (
    (error.code === "PT409" &&
      [
        "task_version_metadata_mismatch",
        "task_stage_metadata_mismatch",
        "task_stage_set_mismatch",
        "task_publication_conflict",
        "release_task_set_mismatch",
        "release_task_mapping_conflict",
        "task_version_published",
      ].includes(error.message)) ||
    error.message === "track_release_metadata_mismatch"
  ) {
    return {
      code: "task.contract.conflict",
      message: `That immutable task or release identity already has different metadata: ${error.message}.`,
    };
  }
  return {
    code: "task.database.rejected",
    message: `${error.code}: ${error.message}`,
  };
}

export function bootstrapTaskDatabaseUrl(
  environment: Readonly<Record<string, string | undefined>>,
): Result<string, BootstrapTaskFailure> {
  const parsed = publisherDatabaseUrl(environment);
  if (!parsed.ok) {
    return err({
      code: "task.database.not_configured",
      message: parsed.error,
    });
  }
  return ok(parsed.value);
}

export function postgresBootstrapTaskDatabase(connectionString: string): BootstrapTaskDatabase {
  return async (request) => {
    const client = publisherDatabaseClient(connectionString);
    try {
      await client.connect();
      const result = await client.query(bootstrapTaskStatement, bootstrapTaskParameters(request));
      const row = bootstrapTaskResultSchema.safeParse(result.rows[0]);
      if (!row.success) {
        return err({
          code: "task.database.rejected",
          message: "The database did not return the published release identity.",
        });
      }
      return ok(row.data);
    } catch (error: unknown) {
      return err(taskPublicationFailure(postgresFailure(error)));
    } finally {
      await client.end().catch(() => undefined);
    }
  };
}
