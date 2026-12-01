import type { Database } from "@ainigma/supabase-types/public";
import { z } from "zod";

type PublicFunctions = Database["public"]["Functions"];
type GeneratedEnrollmentMode = PublicFunctions["set_offering_enrollment_mode"]["Returns"];
type GeneratedAccessRequest = PublicFunctions["list_offering_access_requests"]["Returns"][number];
type GeneratedAllowlistIdentifierKind =
  Database["public"]["Enums"]["offering_roster_identifier_kind"];

export const courseDefinitionKeySchema = z.string().regex(/^[a-z][a-z0-9-]{2,63}$/);
export const courseRouteKeySchema = z.string().regex(/^[a-z][a-z0-9-]{6,192}$/);
export const offeringKeySchema = z.string().regex(/^[a-z][a-z0-9-]{2,127}$/);
export const requestIdSchema = z.string().uuid();
export const identifierValueSchema = z.string().trim().min(1).max(512);
export const decisionReasonSchema = z.string().trim().max(2000);

export const enrollmentModeSchema = z.enum([
  "approval_required",
  "allowlist_auto",
  "closed",
]) satisfies z.ZodType<GeneratedEnrollmentMode>;
export type EnrollmentMode = GeneratedEnrollmentMode;

export const accessRequestStatusSchema = z.enum([
  "pending",
  "approved",
  "rejected",
  "cancelled",
]) satisfies z.ZodType<GeneratedAccessRequest["status"]>;
export type AccessRequestStatus = GeneratedAccessRequest["status"];

export const authorizationStatusSchema = z.enum([
  "preauthorized",
  "not_preauthorized",
  "unverified",
]) satisfies z.ZodType<GeneratedAccessRequest["authorization_status"]>;
export type AuthorizationStatus = GeneratedAccessRequest["authorization_status"];

export const allowlistIdentifierKindSchema = z.enum([
  "email",
  "external_user_id",
  "student_identifier",
]) satisfies z.ZodType<GeneratedAllowlistIdentifierKind>;
export type AllowlistIdentifierKind = GeneratedAllowlistIdentifierKind;

const externalAccessStateSchema = z.enum([
  "not_started",
  "invitation_pending",
  "sso_required",
  "active",
  "failed",
  "revoked",
]) satisfies z.ZodType<NonNullable<GeneratedAccessRequest["external_access_state"]>>;

export const accessRequestSchema = z.object({
  request_id: z.string().uuid(),
  offering_key: z.string().min(1),
  display_name: z.string(),
  external_user_id: z.string().nullable(),
  external_user_handle: z.string().nullable(),
  verified_email: z.string().nullable(),
  reason: z.string().nullable(),
  status: accessRequestStatusSchema,
  authorization_status: authorizationStatusSchema,
  requested_at: z.string(),
  decided_at: z.string().nullable(),
  external_access_state: externalAccessStateSchema.nullable(),
});
export type AccessRequest = z.infer<typeof accessRequestSchema>;

export const allowlistEntryResultSchema = z.object({
  allowlist_entry_id: z.string().uuid(),
  offering_key: z.string().min(1),
  identifier_kind: allowlistIdentifierKindSchema,
  identifier_issuer: z.string().min(1),
  identifier_scheme_version: z.number().int().positive(),
  auto_approved_request_ids: z.array(z.string().uuid()),
  auto_approved_request_count: z.number().int().nonnegative(),
  skipped_request_count: z.number().int().nonnegative(),
});
export type AllowlistEntryResult = z.infer<typeof allowlistEntryResultSchema>;

export type AccessRequestFilters = Readonly<{
  readonly status?: AccessRequestStatus;
  readonly authorizationStatus?: AuthorizationStatus;
}>;
