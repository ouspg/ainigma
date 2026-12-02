import { z } from "zod";

import { trackKeySchema, offeringKeySchema } from "./identifiers.ts";

/** Mirrors private.task_key. */
export const taskKeySchema = z
  .string()
  .regex(/^[a-z][a-z0-9_-]{2,127}$/)
  .brand<"TaskKey">();

/** Mirrors private.category_key. */
export const categoryKeySchema = z
  .string()
  .regex(/^[a-z][a-z0-9_-]{1,63}$/)
  .brand<"CategoryKey">();

/** Mirrors private.task_semver. */
export const taskVersionSchema = z
  .string()
  .min(5)
  .max(255)
  .regex(/^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$/)
  .brand<"TaskVersion">();

export const sourceCommitSchema = z
  .string()
  .regex(/^[0-9a-f]{40}([0-9a-f]{24})?$/)
  .brand<"SourceCommit">();

export const sha256DigestSchema = z
  .string()
  .regex(/^[0-9a-f]{64}$/)
  .brand<"Sha256Digest">();

export const sourceArtifactRefSchema = z
  .string()
  .min(1)
  .max(2048)
  .refine(
    (value) =>
      value === value.trim() &&
      Array.from(value).every((character) => {
        const codePoint = character.codePointAt(0);
        return codePoint !== undefined && codePoint > 31 && codePoint !== 127;
      }),
    { error: "Artifact references must be trimmed and contain no control characters." },
  )
  .brand<"SourceArtifactRef">();

export const submissionDeadlineSchema = z.iso.datetime({ offset: true });

export const trackReleaseIdSchema = z.string().guid().brand<"TrackReleaseId">();

export const bootstrapTaskRequestSchema = z
  .strictObject({
    offeringKey: offeringKeySchema,
    trackKey: trackKeySchema,
    taskKey: taskKeySchema,
    taskVersion: taskVersionSchema,
    categoryKey: categoryKeySchema,
    submissionDeadline: submissionDeadlineSchema,
    sourceCommit: sourceCommitSchema,
    sourceDigest: sha256DigestSchema,
    sourceArtifactRef: sourceArtifactRefSchema,
    expectedReleaseId: trackReleaseIdSchema.nullable(),
  })
  .readonly();

export type BootstrapTaskRequest = z.output<typeof bootstrapTaskRequestSchema>;

export type BootstrapTaskCommand = Readonly<{
  readonly kind: "track.publish-bootstrap-task";
  readonly request: BootstrapTaskRequest;
}>;
