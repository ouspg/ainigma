import { z } from "zod";

import {
  trackReleaseIdSchema,
  sha256DigestSchema,
  sourceArtifactRefSchema,
  sourceCommitSchema,
  submissionDeadlineSchema,
} from "./bootstrap-task.ts";
import { offeringKeySchema } from "./identifiers.ts";
import { filePathSchema } from "./file-path.ts";

export const publishTasksRequestSchema = z
  .strictObject({
    contractFile: filePathSchema,
    offeringKey: offeringKeySchema,
    sourceCommit: sourceCommitSchema,
    sourceDigest: sha256DigestSchema,
    sourceArtifactRef: sourceArtifactRefSchema,
    expectedReleaseId: trackReleaseIdSchema.nullable(),
    submissionDeadline: submissionDeadlineSchema.nullable(),
  })
  .readonly();

export type PublishTasksRequest = z.output<typeof publishTasksRequestSchema>;

export type PublishTasksCommand = Readonly<{
  readonly kind: "track.publish-tasks";
  readonly request: PublishTasksRequest;
}>;
