import { z } from "zod";

import {
  courseDefinitionReleaseIdSchema,
  sha256DigestSchema,
  sourceArtifactRefSchema,
  sourceCommitSchema,
  submissionDeadlineSchema,
} from "./bootstrap-assignment.ts";
import { courseOfferingKeySchema } from "./course-identifiers.ts";
import { filePathSchema } from "./file-path.ts";

export const publishAssignmentsRequestSchema = z
  .strictObject({
    contractFile: filePathSchema,
    offeringKey: courseOfferingKeySchema,
    sourceCommit: sourceCommitSchema,
    sourceDigest: sha256DigestSchema,
    sourceArtifactRef: sourceArtifactRefSchema,
    expectedReleaseId: courseDefinitionReleaseIdSchema.nullable(),
    submissionDeadline: submissionDeadlineSchema.nullable(),
  })
  .readonly();

export type PublishAssignmentsRequest = z.output<typeof publishAssignmentsRequestSchema>;

export type PublishAssignmentsCommand = Readonly<{
  readonly kind: "course.publish-assignments";
  readonly request: PublishAssignmentsRequest;
}>;
