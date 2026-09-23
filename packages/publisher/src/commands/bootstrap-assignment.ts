import { object } from "@optique/core/constructs";
import { message } from "@optique/core/message";
import { map, optional } from "@optique/core/modifiers";
import { option } from "@optique/core/primitives";
import { zod } from "@optique/zod";

import {
  assignmentGroupKeySchema,
  assignmentKeySchema,
  assignmentVersionSchema,
  bootstrapAssignmentRequestSchema,
  courseDefinitionReleaseIdSchema,
  sha256DigestSchema,
  sourceArtifactRefSchema,
  sourceCommitSchema,
  submissionDeadlineSchema,
  type BootstrapAssignmentCommand,
} from "../domain/bootstrap-assignment.ts";
import {
  courseDefinitionKeySchema,
  courseOfferingKeySchema,
} from "../domain/course-identifiers.ts";

export const bootstrapAssignmentCommandParser = map(
  object({
    offeringKey: option(
      "--offering",
      zod(courseOfferingKeySchema, {
        metavar: "KEY",
        placeholder: "security-fundamentals-2026",
      }),
      { description: message`Offering that should expose the assignment.` },
    ),
    courseDefinitionKey: option(
      "--definition",
      zod(courseDefinitionKeySchema, {
        metavar: "KEY",
        placeholder: "security-fundamentals",
      }),
      { description: message`Course definition that owns the immutable release.` },
    ),
    assignmentKey: option(
      "--assignment",
      zod(assignmentKeySchema, { metavar: "KEY", placeholder: "buffer-overflow" }),
      { description: message`Stable key recognized by the remote workers.` },
    ),
    assignmentVersion: optional(
      option(
        "--version",
        zod(assignmentVersionSchema, { metavar: "SEMVER", placeholder: "1.0.0" }),
        { description: message`Immutable assignment contract version. Defaults to 1.0.0.` },
      ),
    ),
    groupKey: optional(
      option(
        "--group",
        zod(assignmentGroupKeySchema, { metavar: "KEY", placeholder: "bootstrap" }),
        { description: message`Assignment group key. Defaults to bootstrap.` },
      ),
    ),
    submissionDeadline: option(
      "--deadline",
      zod(submissionDeadlineSchema, {
        metavar: "TIMESTAMP",
        placeholder: "2026-12-31T23:59:59Z",
      }),
      { description: message`Deadline after which instance provisioning is refused.` },
    ),
    sourceCommit: option(
      "--source-commit",
      zod(sourceCommitSchema, {
        metavar: "SHA",
        placeholder: "0123456789abcdef0123456789abcdef01234567",
      }),
      { description: message`Git commit that produced the immutable builder source.` },
    ),
    sourceDigest: option(
      "--source-digest",
      zod(sha256DigestSchema, {
        metavar: "SHA256",
        placeholder: "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef",
      }),
      { description: message`SHA-256 of the immutable builder source.` },
    ),
    sourceArtifactRef: option(
      "--source-ref",
      zod(sourceArtifactRefSchema, {
        metavar: "REF",
        placeholder: "artifact://course/source.tar.zst",
      }),
      { description: message`Immutable source reference consumed by the artifact builder.` },
    ),
    expectedReleaseId: optional(
      option(
        "--expected-release",
        zod(courseDefinitionReleaseIdSchema, {
          metavar: "UUID",
          placeholder: "60000000-0000-0000-0000-000000000001",
        }),
        {
          description: message`Current release id used as a concurrency fence; omit only for the first release.`,
        },
      ),
    ),
  }),
  (values): BootstrapAssignmentCommand => ({
    kind: "course.publish-bootstrap-assignment",
    request: bootstrapAssignmentRequestSchema.parse({
      ...values,
      assignmentVersion: values.assignmentVersion ?? "1.0.0",
      groupKey: values.groupKey ?? "bootstrap",
      expectedReleaseId: values.expectedReleaseId ?? null,
    }),
  }),
);
