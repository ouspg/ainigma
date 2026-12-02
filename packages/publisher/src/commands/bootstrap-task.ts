import { object } from "@optique/core/constructs";
import { message } from "@optique/core/message";
import { map, optional } from "@optique/core/modifiers";
import { option } from "@optique/core/primitives";
import { zod } from "@optique/zod";

import {
  categoryKeySchema,
  taskKeySchema,
  taskVersionSchema,
  bootstrapTaskRequestSchema,
  trackReleaseIdSchema,
  sha256DigestSchema,
  sourceArtifactRefSchema,
  sourceCommitSchema,
  submissionDeadlineSchema,
  type BootstrapTaskCommand,
} from "../domain/bootstrap-task.ts";
import { trackKeySchema, offeringKeySchema } from "../domain/identifiers.ts";

export const bootstrapTaskCommandParser = map(
  object({
    offeringKey: option(
      "--offering",
      zod(offeringKeySchema, {
        metavar: "KEY",
        placeholder: "security-fundamentals-2026",
      }),
      { description: message`Offering that should expose the task.` },
    ),
    trackKey: option(
      "--definition",
      zod(trackKeySchema, {
        metavar: "KEY",
        placeholder: "security-fundamentals",
      }),
      { description: message`Track that owns the immutable release.` },
    ),
    taskKey: option(
      "--task",
      zod(taskKeySchema, { metavar: "KEY", placeholder: "buffer-overflow" }),
      { description: message`Stable key recognized by the remote workers.` },
    ),
    taskVersion: optional(
      option("--version", zod(taskVersionSchema, { metavar: "SEMVER", placeholder: "1.0.0" }), {
        description: message`Immutable task contract version. Defaults to 1.0.0.`,
      }),
    ),
    categoryKey: optional(
      option("--group", zod(categoryKeySchema, { metavar: "KEY", placeholder: "bootstrap" }), {
        description: message`Category key. Defaults to bootstrap.`,
      }),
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
        zod(trackReleaseIdSchema, {
          metavar: "UUID",
          placeholder: "60000000-0000-0000-0000-000000000001",
        }),
        {
          description: message`Current release id used as a concurrency fence; omit only for the first release.`,
        },
      ),
    ),
  }),
  (values): BootstrapTaskCommand => ({
    kind: "track.publish-bootstrap-task",
    request: bootstrapTaskRequestSchema.parse({
      ...values,
      taskVersion: values.taskVersion ?? "1.0.0",
      categoryKey: values.categoryKey ?? "bootstrap",
      expectedReleaseId: values.expectedReleaseId ?? null,
    }),
  }),
);
