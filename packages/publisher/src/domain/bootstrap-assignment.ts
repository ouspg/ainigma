import { z } from "zod";

import { courseDefinitionKeySchema, courseOfferingKeySchema } from "./course-identifiers.ts";

/** Mirrors private.assignment_key. */
export const assignmentKeySchema = z
  .string()
  .regex(/^[a-z][a-z0-9_-]{2,127}$/)
  .brand<"AssignmentKey">();

/** Mirrors private.assignment_group_key. */
export const assignmentGroupKeySchema = z
  .string()
  .regex(/^[a-z][a-z0-9_-]{1,63}$/)
  .brand<"AssignmentGroupKey">();

/** Mirrors private.assignment_semver. */
export const assignmentVersionSchema = z
  .string()
  .min(5)
  .max(255)
  .regex(
    /^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)(-[0-9A-Za-z-]+(\.[0-9A-Za-z-]+)*)?(\+[0-9A-Za-z-]+(\.[0-9A-Za-z-]+)*)?$/,
  )
  .brand<"AssignmentVersion">();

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

export const courseDefinitionReleaseIdSchema = z
  .string()
  .guid()
  .brand<"CourseDefinitionReleaseId">();

export const bootstrapAssignmentRequestSchema = z
  .strictObject({
    offeringKey: courseOfferingKeySchema,
    courseDefinitionKey: courseDefinitionKeySchema,
    assignmentKey: assignmentKeySchema,
    assignmentVersion: assignmentVersionSchema,
    groupKey: assignmentGroupKeySchema,
    submissionDeadline: submissionDeadlineSchema,
    sourceCommit: sourceCommitSchema,
    sourceDigest: sha256DigestSchema,
    sourceArtifactRef: sourceArtifactRefSchema,
    expectedReleaseId: courseDefinitionReleaseIdSchema.nullable(),
  })
  .readonly();

export type BootstrapAssignmentRequest = z.output<typeof bootstrapAssignmentRequestSchema>;

export type BootstrapAssignmentCommand = Readonly<{
  readonly kind: "course.publish-bootstrap-assignment";
  readonly request: BootstrapAssignmentRequest;
}>;
