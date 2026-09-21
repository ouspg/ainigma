import { z } from "zod";

import {
  authUserIdSchema,
  courseDefinitionKeySchema,
  courseOfferingKeySchema,
  type CourseOfferingKey,
} from "./course-identifiers.ts";
import { err, ok, type Result } from "./result.ts";

/**
 * The database remains the authority for every constraint below; these schemas
 * only reject input that a round trip would reject more expensively.
 */

/** Mirrors public.courses_code_check. */
export const offeringCodeSchema = z.string().trim().min(1).max(32);

export type OfferingCode = z.output<typeof offeringCodeSchema>;

/** Mirrors public.courses_external_url_check. */
export const offeringExternalUrlSchema = z.string().max(2048).regex(/^https?:\/\//);

export type OfferingExternalUrl = z.output<typeof offeringExternalUrlSchema>;

/** Mirrors the timestamp form accepted by public.courses_time_window_check. */
export const offeringTimestampSchema = z.iso.datetime({ offset: true });

export type OfferingTimestamp = z.output<typeof offeringTimestampSchema>;

/**
 * The subset of private.course_offering_status a new offering may start in.
 * `archived` is reachable through the lifecycle, never through creation.
 */
export const offeringCreateStatusSchema = z.enum(["draft", "published"]);

export type OfferingCreateStatus = z.output<typeof offeringCreateStatusSchema>;

/** Mirrors private.course_membership_verification. */
export const membershipVerificationSchema = z.enum(["external_membership", "approval_only"]);

export type MembershipVerification = z.output<typeof membershipVerificationSchema>;

/**
 * The closed request contract. Unknown fields are errors because every field
 * here maps to an explicit database parameter, and the parsed output is the
 * domain value the database boundary consumes.
 */
export const offeringCreateRequestSchema = z
  .strictObject({
    offeringKey: courseOfferingKeySchema,
    courseDefinitionKey: courseDefinitionKeySchema,
    code: offeringCodeSchema,
    ownerAuthUserId: authUserIdSchema,
    startsAt: offeringTimestampSchema.nullable(),
    endsAt: offeringTimestampSchema.nullable(),
    externalUrl: offeringExternalUrlSchema.nullable(),
    membershipVerification: membershipVerificationSchema,
    status: offeringCreateStatusSchema,
  })
  .readonly();

export type OfferingCreateRequest = z.output<typeof offeringCreateRequestSchema>;

/** Stable machine-readable codes for input the database would also reject. */
export type OfferingCreateFailureCode = "offering.request.invalid" | "offering.time_window.invalid";

export type OfferingCreateFailure = Readonly<{
  readonly code: OfferingCreateFailureCode;
  readonly message: string;
}>;

/**
 * `public.courses_time_window_check` expressed as a domain rule. An offering
 * with an inverted window is a value, not an exception, so this returns a
 * `Result` that the CLI maps to a usage diagnostic.
 */
export function validateOfferingTimeWindow(
  startsAt: OfferingTimestamp | null,
  endsAt: OfferingTimestamp | null,
): Result<void, OfferingCreateFailure> {
  if (startsAt === null || endsAt === null) return ok(undefined);
  if (Date.parse(endsAt) > Date.parse(startsAt)) return ok(undefined);
  return err({
    code: "offering.time_window.invalid",
    message: "--ends-at must be later than --starts-at.",
  });
}

/**
 * A parse result, not a command: the CLI reports the failure variant as a usage
 * error and never reaches the application handler with it.
 */
export type OfferingCreateCommand =
  | { readonly kind: "offering.create"; readonly request: OfferingCreateRequest }
  | {
      readonly kind: "offering.create.invalid";
      readonly offeringKey: CourseOfferingKey;
      readonly failure: OfferingCreateFailure;
    };
