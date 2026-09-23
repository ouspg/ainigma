import { z } from "zod";

import {
  courseDefinitionReleaseIdSchema,
  type BootstrapAssignmentRequest,
} from "../domain/bootstrap-assignment.ts";
import { err, ok, type Result } from "../domain/result.ts";
import {
  postgresFailure,
  publisherDatabaseClient,
  publisherDatabaseUrl,
} from "../publisher-database.ts";

export const bootstrapAssignmentResultSchema = z.strictObject({
  course_definition_release_id: courseDefinitionReleaseIdSchema,
  published_assignment_count: z.number().int().nonnegative(),
});

export type BootstrapAssignmentOutcome = z.output<typeof bootstrapAssignmentResultSchema>;

export type BootstrapAssignmentFailureCode =
  | "assignment.database.not_configured"
  | "assignment.database.unreachable"
  | "assignment.database.denied"
  | "assignment.database.rejected"
  | "assignment.offering.unknown"
  | "assignment.offering.archived"
  | "assignment.release.conflict"
  | "assignment.contract.conflict";

export type BootstrapAssignmentFailure = Readonly<{
  readonly code: BootstrapAssignmentFailureCode;
  readonly message: string;
}>;

export type BootstrapAssignmentDatabase = (
  request: BootstrapAssignmentRequest,
) => Promise<Result<BootstrapAssignmentOutcome, BootstrapAssignmentFailure>>;

export const bootstrapAssignmentStatement = `with registered_release as materialized (
  select private.register_course_definition_release(
    $2::text,
    $7::text,
    $8::text,
    $9::text
  ) as id
), publication as materialized (
  select private.publish_assignment_release(
    ($2::text || '-' || $1::text),
    registered_release.id,
    jsonb_build_array(jsonb_build_object(
      'assignment_key', $3::text,
      'assignment_version', $4::text,
      'backend', 'instance',
      'points', jsonb_build_object('numerator', 0, 'denominator', 1),
      'group_key', $5::text,
      'submission_deadline', $6::timestamptz,
      'required_capabilities', jsonb_build_array('bootstrap-instance'),
      'required_labels', jsonb_build_object(),
      'content_digest', $8::text,
      'subparts', jsonb_build_array(jsonb_build_object(
        'subpart_key', 'started',
        'subpart_type', 'bookmark',
        'weight', 0,
        'is_required', false
      ))
    )),
    $10::uuid
  ) as assignment_count
  from registered_release
)
select registered_release.id as course_definition_release_id,
       publication.assignment_count::integer as published_assignment_count
from registered_release
cross join publication`;

export function bootstrapAssignmentParameters(
  request: BootstrapAssignmentRequest,
): [
  BootstrapAssignmentRequest["offeringKey"],
  BootstrapAssignmentRequest["courseDefinitionKey"],
  BootstrapAssignmentRequest["assignmentKey"],
  BootstrapAssignmentRequest["assignmentVersion"],
  BootstrapAssignmentRequest["groupKey"],
  BootstrapAssignmentRequest["submissionDeadline"],
  BootstrapAssignmentRequest["sourceCommit"],
  BootstrapAssignmentRequest["sourceDigest"],
  BootstrapAssignmentRequest["sourceArtifactRef"],
  BootstrapAssignmentRequest["expectedReleaseId"],
] {
  return [
    request.offeringKey,
    request.courseDefinitionKey,
    request.assignmentKey,
    request.assignmentVersion,
    request.groupKey,
    request.submissionDeadline,
    request.sourceCommit,
    request.sourceDigest,
    request.sourceArtifactRef,
    request.expectedReleaseId,
  ];
}

export function assignmentPublicationFailure(error: {
  readonly code?: string | undefined;
  readonly message: string;
}): BootstrapAssignmentFailure {
  if (error.code === undefined) {
    return {
      code: "assignment.database.unreachable",
      message: `Could not reach the database: ${error.message}`,
    };
  }
  if (error.code === "42501") {
    return {
      code: "assignment.database.denied",
      message:
        "The connection role may not publish assignments. Connect with a role that inherits ainigma_publisher.",
    };
  }
  if (error.code === "PT404" && error.message === "course_not_found") {
    return {
      code: "assignment.offering.unknown",
      message: "No course offering matches --offering.",
    };
  }
  if (error.code === "PT409" && error.message === "course_offering_archived") {
    return {
      code: "assignment.offering.archived",
      message: "Archived offerings cannot publish assignments.",
    };
  }
  if (
    error.code === "PT409" &&
    ["course_release_changed", "release_assignment_set_published"].includes(error.message)
  ) {
    return {
      code: "assignment.release.conflict",
      message: `The offering or immutable release changed concurrently: ${error.message}.`,
    };
  }
  if (
    (error.code === "PT409" &&
      [
        "assignment_version_metadata_mismatch",
        "assignment_subpart_metadata_mismatch",
        "assignment_subpart_set_mismatch",
        "assignment_publication_conflict",
        "release_assignment_set_mismatch",
        "release_assignment_mapping_conflict",
        "assignment_version_published",
      ].includes(error.message)) ||
    error.message === "course_definition_release_metadata_mismatch"
  ) {
    return {
      code: "assignment.contract.conflict",
      message: `That immutable assignment or release identity already has different metadata: ${error.message}.`,
    };
  }
  return {
    code: "assignment.database.rejected",
    message: `${error.code}: ${error.message}`,
  };
}

export function bootstrapAssignmentDatabaseUrl(
  environment: Readonly<Record<string, string | undefined>>,
): Result<string, BootstrapAssignmentFailure> {
  const parsed = publisherDatabaseUrl(environment);
  if (!parsed.ok) {
    return err({
      code: "assignment.database.not_configured",
      message: parsed.error,
    });
  }
  return ok(parsed.value);
}

export function postgresBootstrapAssignmentDatabase(
  connectionString: string,
): BootstrapAssignmentDatabase {
  return async (request) => {
    const client = publisherDatabaseClient(connectionString);
    try {
      await client.connect();
      const result = await client.query(
        bootstrapAssignmentStatement,
        bootstrapAssignmentParameters(request),
      );
      const row = bootstrapAssignmentResultSchema.safeParse(result.rows[0]);
      if (!row.success) {
        return err({
          code: "assignment.database.rejected",
          message: "The database did not return the published release identity.",
        });
      }
      return ok(row.data);
    } catch (error: unknown) {
      return err(assignmentPublicationFailure(postgresFailure(error)));
    } finally {
      await client.end().catch(() => undefined);
    }
  };
}
