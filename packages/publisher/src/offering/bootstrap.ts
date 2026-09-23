import type { Database as PrivateDatabase } from "@ainigma/supabase-types/private";

import type {
  AuthUserId,
  CourseDefinitionKey,
  CourseOfferingId,
  CourseOfferingKey,
} from "../domain/course-identifiers.ts";
import type {
  GithubCourseDefinitionConfiguration,
  MembershipVerification,
  OfferingCode,
  OfferingCreateRequest,
  OfferingCreateStatus,
  OfferingExternalUrl,
  OfferingTimestamp,
} from "../domain/offering-create.ts";

type ProvisionLiveCourseOffering =
  PrivateDatabase["private"]["Functions"]["provision_live_course_offering"];
type ProvisionLiveCourseOfferingArgs = ProvisionLiveCourseOffering["Args"];
type ConfigureGithubCourseDefinition =
  PrivateDatabase["private"]["Functions"]["configure_github_course_definition"];
type ConfigureGithubCourseDefinitionArgs = ConfigureGithubCourseDefinition["Args"];

/**
 * A complete map makes renamed, added, or removed generated RPC arguments a
 * compile-time failure instead of silently shifting positional SQL parameters.
 */
const bootstrapParameterPosition = {
  p_offering_key: 1,
  p_course_definition_key: 2,
  p_code: 3,
  p_owner_auth_user_id: 4,
  p_starts_at: 5,
  p_ends_at: 6,
  p_external_url: 7,
  p_membership_verification: 8,
  p_status: 9,
} as const satisfies Readonly<Record<keyof ProvisionLiveCourseOfferingArgs, number>>;

const githubConfigurationParameterPosition = {
  p_course_definition_key: 1,
  p_external_group_id: 2,
  p_external_group_handle: 3,
  p_repository_template_owner: 4,
  p_repository_template_name: 5,
  p_invitation_email_domain: 6,
} as const satisfies Readonly<Record<keyof ConfigureGithubCourseDefinitionArgs, number>>;

/**
 * The single column {@link bootstrapStatement} returns. Shared so the statement
 * and the row parser cannot disagree about the name.
 */
export const bootstrapResultColumn = "course_id";

/**
 * `private.provision_live_course_offering` resolves the Auth user to a profile,
 * creates the rolling offering plus its initial owner membership and audit
 * event, and serializes retries so re-running is a no-op rather than a duplicate.
 *
 * A new offering deliberately starts without a synthetic release. Once a real
 * compiler release is published, the same offering advances while this retry-safe
 * registration call continues to resolve it.
 */
export const bootstrapStatement = `select private.provision_live_course_offering(
  p_offering_key => $${bootstrapParameterPosition.p_offering_key}::text,
  p_course_definition_key => $${bootstrapParameterPosition.p_course_definition_key}::text,
  p_code => $${bootstrapParameterPosition.p_code}::text,
  p_owner_auth_user_id => $${bootstrapParameterPosition.p_owner_auth_user_id}::uuid,
  p_starts_at => $${bootstrapParameterPosition.p_starts_at}::timestamptz,
  p_ends_at => $${bootstrapParameterPosition.p_ends_at}::timestamptz,
  p_external_url => $${bootstrapParameterPosition.p_external_url}::text,
  p_membership_verification => $${bootstrapParameterPosition.p_membership_verification}::private.course_membership_verification,
  p_status => $${bootstrapParameterPosition.p_status}::private.course_offering_status
) as ${bootstrapResultColumn}`;

/**
 * GitHub is explicit at the adapter boundary, while the persisted arguments use
 * the same provider-neutral identifiers consumed by the external-access worker.
 */
export const githubConfigurationStatement = `select private.configure_github_course_definition(
  p_course_definition_key => $${githubConfigurationParameterPosition.p_course_definition_key}::text,
  p_external_group_id => $${githubConfigurationParameterPosition.p_external_group_id}::text,
  p_external_group_handle => $${githubConfigurationParameterPosition.p_external_group_handle}::text,
  p_repository_template_owner => $${githubConfigurationParameterPosition.p_repository_template_owner}::text,
  p_repository_template_name => $${githubConfigurationParameterPosition.p_repository_template_name}::text,
  p_invitation_email_domain => $${githubConfigurationParameterPosition.p_invitation_email_domain}::text
)`;

/** Generated return contract before the UUID is validated and branded. */
export type OfferingBootstrapRow = Readonly<{
  [bootstrapResultColumn]: ProvisionLiveCourseOffering["Returns"];
}>;

/** The exact element types of {@link bootstrapStatement}'s placeholders, in order. */
export type OfferingBootstrapParameters = readonly [
  CourseOfferingKey,
  CourseDefinitionKey,
  OfferingCode,
  AuthUserId,
  OfferingTimestamp | null,
  OfferingTimestamp | null,
  OfferingExternalUrl | null,
  MembershipVerification,
  OfferingCreateStatus,
];

export function bootstrapParameters(request: OfferingCreateRequest): OfferingBootstrapParameters {
  return [
    request.offeringKey,
    request.courseDefinitionKey,
    request.code,
    request.ownerAuthUserId,
    request.startsAt,
    request.endsAt,
    request.externalUrl,
    request.membershipVerification,
    request.status,
  ];
}

export type GithubConfigurationParameters = readonly [
  CourseDefinitionKey,
  string,
  string,
  string,
  string,
  string | null,
];

export function githubConfigurationParameters(
  courseDefinitionKey: CourseDefinitionKey,
  configuration: GithubCourseDefinitionConfiguration,
): GithubConfigurationParameters {
  return [
    courseDefinitionKey,
    configuration.externalGroupId,
    configuration.externalGroupHandle,
    configuration.repositoryTemplateOwner,
    configuration.repositoryTemplateName,
    configuration.invitationEmailDomain,
  ];
}

export type OfferingBootstrapOutcome = Readonly<{
  readonly courseId: CourseOfferingId;
}>;

/**
 * Stable codes for the failures an operator can act on. The database raises each
 * as `raise ... using message = '<token>'`, so the SQLSTATE and message pair is
 * the contract and the wording below is its translation.
 */
export type OfferingBootstrapFailureCode =
  | "offering.database.not_configured"
  | "offering.database.unreachable"
  | "offering.database.denied"
  | "offering.database.rejected"
  | "offering.owner.unknown"
  | "offering.definition.unknown"
  | "offering.key.conflict"
  | "offering.owner.missing"
  | "offering.owner.conflict"
  | "offering.external.configuration_conflict";

export type OfferingBootstrapFailure = Readonly<{
  readonly code: OfferingBootstrapFailureCode;
  readonly message: string;
}>;

/** The SQLSTATE and message token each database rejection is translated from. */
const bootstrapRejections = [
  {
    sqlState: "PT409",
    token: "course_definition_external_configuration_conflict",
    code: "offering.external.configuration_conflict",
    message:
      "That course definition already has different external-provider configuration. Offering creation never retargets it.",
  },
  {
    sqlState: "P0002",
    token: "auth_user_not_found",
    code: "offering.owner.unknown",
    message:
      "No Supabase Auth user has that id. The owner must sign in at least once before they can own an offering.",
  },
  {
    sqlState: "PT404",
    token: "course_definition_not_found",
    code: "offering.definition.unknown",
    message:
      "No admitted course definition matches that key. Admit the definition before creating an offering for it.",
  },
  {
    sqlState: "PT409",
    token: "offering_key_definition_conflict",
    code: "offering.key.conflict",
    message:
      "That offering key already exists for a different course definition. Offering keys are immutable.",
  },
  {
    sqlState: "PT409",
    token: "course_offering_owner_missing",
    code: "offering.owner.missing",
    message:
      "That offering already exists without an active owner. Repair the membership instead of re-provisioning.",
  },
  {
    sqlState: "PT409",
    token: "course_offering_owner_conflict",
    code: "offering.owner.conflict",
    message:
      "That offering already exists with a different owner. Ownership is transferred, never reassigned silently.",
  },
] as const satisfies readonly {
  readonly sqlState: string;
  readonly token: string;
  readonly code: OfferingBootstrapFailureCode;
  readonly message: string;
}[];

/**
 * Translate a PostgreSQL error into a stable failure. A missing SQLSTATE means
 * the request never reached the server, which is a transport failure rather
 * than a rejection, and carries a distinct code for that reason.
 */
export function describeBootstrapFailure(error: {
  readonly code?: string | undefined;
  readonly message: string;
}): OfferingBootstrapFailure {
  if (error.code === undefined) {
    return {
      code: "offering.database.unreachable",
      message: `Could not reach the database: ${error.message}`,
    };
  }
  if (error.code === "42501") {
    return {
      code: "offering.database.denied",
      message:
        "The connection role may not register course offerings. Connect with a role that inherits ainigma_publisher.",
    };
  }
  for (const rejection of bootstrapRejections) {
    if (rejection.sqlState !== error.code) continue;
    if (rejection.token !== error.message) continue;
    return { code: rejection.code, message: rejection.message };
  }
  return {
    code: "offering.database.rejected",
    message: `${error.code}: ${error.message}`,
  };
}
