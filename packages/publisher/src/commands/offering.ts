import { object } from "@optique/core/constructs";
import { message } from "@optique/core/message";
import { map, optional } from "@optique/core/modifiers";
import { option } from "@optique/core/primitives";
import { zod } from "@optique/zod";

import {
  authUserIdSchema,
  courseDefinitionKeySchema,
  courseOfferingKeySchema,
} from "../domain/course-identifiers.ts";
import {
  membershipVerificationSchema,
  offeringCodeSchema,
  offeringCreateRequestSchema,
  offeringCreateStatusSchema,
  offeringExternalUrlSchema,
  offeringTimestampSchema,
  validateOfferingTimeWindow,
  type OfferingCreateCommand,
} from "../domain/offering-create.ts";

const placeholderAuthUserId = "00000000-0000-4000-8000-000000000000";

export const offeringCreateCommandParser = map(
  object({
    offeringKey: option(
      "--offering",
      zod(courseOfferingKeySchema, { metavar: "KEY", placeholder: "security-fundamentals-2026" }),
      { description: message`Offering key for the new operational course space.` },
    ),
    courseDefinitionKey: option(
      "--definition",
      zod(courseDefinitionKeySchema, {
        metavar: "KEY",
        placeholder: "security-fundamentals",
      }),
      { description: message`Admitted course definition the offering renders.` },
    ),
    code: option("--code", zod(offeringCodeSchema, { metavar: "CODE", placeholder: "IC00AJ74" }), {
      description: message`Short offering code shown in course listings.`,
    }),
    ownerAuthUserId: option(
      "--owner",
      zod(authUserIdSchema, { metavar: "UUID", placeholder: placeholderAuthUserId }),
      {
        description: message`Supabase Auth user id of the initial owner. The user must have signed in at least once.`,
      },
    ),
    status: optional(
      option(
        "--status",
        zod(offeringCreateStatusSchema, {
          metavar: "STATUS",
          placeholder: offeringCreateStatusSchema.parse("published"),
        }),
        { description: message`Offering lifecycle status. Defaults to published.` },
      ),
    ),
    membershipVerification: optional(
      option(
        "--verification",
        zod(membershipVerificationSchema, {
          metavar: "MODE",
          placeholder: membershipVerificationSchema.parse("approval_only"),
        }),
        {
          description: message`Post-approval membership gate; external_membership needs the definition's provider group.`,
        },
      ),
    ),
    startsAt: optional(
      option(
        "--starts-at",
        zod(offeringTimestampSchema, {
          metavar: "TIMESTAMP",
          placeholder: "2026-09-01T00:00:00Z",
        }),
        { description: message`Offering start timestamp.` },
      ),
    ),
    endsAt: optional(
      option(
        "--ends-at",
        zod(offeringTimestampSchema, {
          metavar: "TIMESTAMP",
          placeholder: "2026-12-31T00:00:00Z",
        }),
        { description: message`Offering end timestamp.` },
      ),
    ),
    externalUrl: optional(
      option(
        "--external-url",
        zod(offeringExternalUrlSchema, {
          metavar: "URL",
          placeholder: "https://example.test/course",
        }),
        { description: message`External course page linked from the offering.` },
      ),
    ),
  }),
  (values): OfferingCreateCommand => {
    // Optique's Standard Schema adapter currently preserves the runtime check
    // but widens branded string outputs. Reparse once before the value enters
    // the domain so invalid branches retain the canonical offering-key brand.
    const offeringKey = courseOfferingKeySchema.parse(values.offeringKey);
    const request = offeringCreateRequestSchema.safeParse({
      offeringKey,
      courseDefinitionKey: values.courseDefinitionKey,
      code: values.code,
      ownerAuthUserId: values.ownerAuthUserId,
      startsAt: values.startsAt ?? null,
      endsAt: values.endsAt ?? null,
      externalUrl: values.externalUrl ?? null,
      membershipVerification: values.membershipVerification ?? "approval_only",
      status: values.status ?? "published",
    });
    // The grammar validates every field individually, so this is defensive; the
    // cross-field window rule below is the reachable rejection.
    if (!request.success) {
      return {
        kind: "offering.create.invalid",
        offeringKey,
        failure: {
          code: "offering.request.invalid",
          message: request.error.issues.map((issue) => issue.message).join("; "),
        },
      };
    }

    const window = validateOfferingTimeWindow(request.data.startsAt, request.data.endsAt);
    if (!window.ok) {
      return {
        kind: "offering.create.invalid",
        offeringKey,
        failure: window.error,
      };
    }

    return { kind: "offering.create", request: request.data };
  },
);
