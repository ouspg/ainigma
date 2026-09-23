import { object } from "@optique/core/constructs";
import { message } from "@optique/core/message";
import { map, optional } from "@optique/core/modifiers";
import { option } from "@optique/core/primitives";
import { zod } from "@optique/zod";

import {
  courseDefinitionReleaseIdSchema,
  sha256DigestSchema,
  sourceArtifactRefSchema,
  sourceCommitSchema,
  submissionDeadlineSchema,
} from "../domain/bootstrap-assignment.ts";
import { courseOfferingKeySchema } from "../domain/course-identifiers.ts";
import { filePathSchema } from "../domain/file-path.ts";
import {
  publishAssignmentsRequestSchema,
  type PublishAssignmentsCommand,
} from "../domain/publish-assignments.ts";

export const publishAssignmentsCommandParser = map(
  object({
    contractFile: option(
      "--contract",
      zod(filePathSchema, { metavar: "PATH", placeholder: "contract/course.toml" }),
      {
        description: message`Validated worker TOML containing the assignment release.`,
      },
    ),
    offeringKey: option(
      "--offering",
      zod(courseOfferingKeySchema, { metavar: "KEY", placeholder: "autumn-2026" }),
      {
        description: message`Offering to publish the assignments into.`,
      },
    ),
    sourceCommit: option(
      "--source-commit",
      zod(sourceCommitSchema, {
        metavar: "SHA",
        placeholder: "0123456789abcdef0123456789abcdef01234567",
      }),
      {
        description: message`Immutable source Git commit.`,
      },
    ),
    sourceDigest: option(
      "--source-digest",
      zod(sha256DigestSchema, {
        metavar: "SHA256",
        placeholder: "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef",
      }),
      {
        description: message`SHA-256 of the immutable source bundle.`,
      },
    ),
    sourceArtifactRef: option(
      "--source-ref",
      zod(sourceArtifactRefSchema, {
        metavar: "REF",
        placeholder: "artifact://course/source.tar.zst",
      }),
      {
        description: message`Immutable source artifact reference.`,
      },
    ),
    expectedReleaseId: optional(
      option(
        "--expected-release",
        zod(courseDefinitionReleaseIdSchema, {
          metavar: "UUID",
          placeholder: "60000000-0000-0000-0000-000000000001",
        }),
        {
          description: message`Current release id for compare-and-swap; omit only for the first release.`,
        },
      ),
    ),
    submissionDeadline: optional(
      option(
        "--deadline",
        zod(submissionDeadlineSchema, {
          metavar: "TIMESTAMP",
          placeholder: "2026-12-31T23:59:59Z",
        }),
        {
          description: message`Optional offering-wide assignment deadline.`,
        },
      ),
    ),
  }),
  (values): PublishAssignmentsCommand => ({
    kind: "course.publish-assignments",
    request: publishAssignmentsRequestSchema.parse({
      ...values,
      expectedReleaseId: values.expectedReleaseId ?? null,
      submissionDeadline: values.submissionDeadline ?? null,
    }),
  }),
);
