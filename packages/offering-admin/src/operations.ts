import type { Database } from "@ainigma/supabase-types/public";
import { z } from "zod";
import type { SupabaseClient } from "@supabase/supabase-js";

import {
  accessRequestSchema,
  accessRequestStatusSchema,
  allowlistEntryResultSchema,
  allowlistIdentifierKindSchema,
  authorizationStatusSchema,
  decisionReasonSchema,
  enrollmentModeSchema,
  identifierValueSchema,
  offeringRouteKeySchema,
  requestIdSchema,
  type AccessRequest,
  type AccessRequestFilters,
  type AllowlistEntryResult,
  type AllowlistIdentifierKind,
  type EnrollmentMode,
} from "./contracts.ts";

const countSchema = z.number().int().nonnegative();

type PublicFunctions = Database["public"]["Functions"];
type OfferingAdminRpcName =
  | "set_offering_enrollment_mode"
  | "list_offering_access_requests"
  | "add_offering_roster_allowlist_entry"
  | "approve_offering_access_requests"
  | "reject_offering_access_requests";
type OfferingAdminRpcArgs<Name extends OfferingAdminRpcName> = PublicFunctions[Name]["Args"];

export type RpcError = Readonly<{
  readonly code?: string;
  readonly message: string;
  readonly details?: string;
  readonly hint?: string;
}>;

export class OfferingOperationsError extends Error {
  public readonly code: string | undefined;
  public readonly details: string | undefined;
  public readonly hint: string | undefined;

  public constructor(message: string, error?: RpcError) {
    super(message);
    this.name = "OfferingOperationsError";
    this.code = error?.code;
    this.details = error?.details;
    this.hint = error?.hint;
  }
}

export type OfferingRpcResponse = Readonly<{
  readonly data: unknown;
  readonly error: RpcError | null;
}>;

export type OfferingRpcInvoker = <Name extends OfferingAdminRpcName>(
  name: Name,
  args: OfferingAdminRpcArgs<Name>,
) => PromiseLike<OfferingRpcResponse>;

export type OfferingOperations = Readonly<{
  readonly setEnrollmentMode: (
    offeringRouteKey: string,
    enrollmentMode: EnrollmentMode,
  ) => Promise<EnrollmentMode>;
  readonly listAccessRequests: (
    offeringRouteKey: string,
    filters?: AccessRequestFilters,
  ) => Promise<readonly AccessRequest[]>;
  readonly addAllowlistEntry: (
    offeringRouteKey: string,
    identifierKind: AllowlistIdentifierKind,
    identifierValue: string,
  ) => Promise<AllowlistEntryResult>;
  readonly approveAccessRequests: (
    offeringRouteKey: string,
    requestIds?: readonly string[],
  ) => Promise<number>;
  readonly rejectAccessRequests: (
    offeringRouteKey: string,
    requestIds?: readonly string[],
    decisionReason?: string,
  ) => Promise<number>;
}>;

function validateOfferingRouteKey(offeringRouteKey: string): string {
  return offeringRouteKeySchema.parse(offeringRouteKey);
}

function validateRequestIds(requestIds: readonly string[] | undefined): string[] | undefined {
  if (requestIds === undefined) return undefined;
  return requestIds.map((requestId) => requestIdSchema.parse(requestId));
}

async function invoke<Name extends OfferingAdminRpcName, T>(
  rpc: OfferingRpcInvoker,
  name: Name,
  args: OfferingAdminRpcArgs<Name>,
  parse: (data: unknown) => T,
): Promise<T> {
  let response: OfferingRpcResponse;
  try {
    response = await rpc(name, args);
  } catch (error: unknown) {
    const message = error instanceof Error ? error.message : "Supabase request failed.";
    throw new OfferingOperationsError(message);
  }

  if (response.error !== null) {
    throw new OfferingOperationsError(response.error.message, response.error);
  }

  try {
    return parse(response.data);
  } catch (error: unknown) {
    const message = error instanceof Error ? error.message : "Unexpected RPC response.";
    throw new OfferingOperationsError(`Invalid response from ${name}: ${message}`);
  }
}

function operationRpc(client: SupabaseClient<Database>): OfferingRpcInvoker {
  return (name, args) => client.rpc(name, args);
}

export function createOfferingOperations(client: SupabaseClient<Database>): OfferingOperations {
  return createOfferingOperationsFromRpc(operationRpc(client));
}

/** A small adapter seam for tests and non-Supabase clients used by an admin UI. */
export function createOfferingOperationsFromRpc(rpc: OfferingRpcInvoker): OfferingOperations {
  return {
    async setEnrollmentMode(offeringRouteKey, enrollmentMode) {
      const key = validateOfferingRouteKey(offeringRouteKey);
      const mode = enrollmentModeSchema.parse(enrollmentMode);
      return invoke(
        rpc,
        "set_offering_enrollment_mode",
        { p_offering_route_key: key, p_enrollment_mode: mode },
        (data) => enrollmentModeSchema.parse(data),
      );
    },

    async listAccessRequests(offeringRouteKey, filters) {
      const args: OfferingAdminRpcArgs<"list_offering_access_requests"> = {
        p_offering_route_key: validateOfferingRouteKey(offeringRouteKey),
      };
      if (filters?.status !== undefined) {
        args["p_status"] = accessRequestStatusSchema.parse(filters.status);
      }
      if (filters?.authorizationStatus !== undefined) {
        args["p_authorization_filter"] = authorizationStatusSchema.parse(
          filters.authorizationStatus,
        );
      }
      return invoke(rpc, "list_offering_access_requests", args, (data) =>
        z.array(accessRequestSchema).parse(data),
      );
    },

    async addAllowlistEntry(offeringRouteKey, identifierKind, identifierValue) {
      const key = validateOfferingRouteKey(offeringRouteKey);
      const kind = allowlistIdentifierKindSchema.parse(identifierKind);
      const value = identifierValueSchema.parse(identifierValue);
      return invoke(
        rpc,
        "add_offering_roster_allowlist_entry",
        {
          p_offering_route_key: key,
          p_identifier_kind: kind,
          p_identifier_value: value,
        },
        (data) => allowlistEntryResultSchema.parse(data),
      );
    },

    async approveAccessRequests(offeringRouteKey, requestIds) {
      const args: OfferingAdminRpcArgs<"approve_offering_access_requests"> = {
        p_offering_route_key: validateOfferingRouteKey(offeringRouteKey),
      };
      const validatedIds = validateRequestIds(requestIds);
      if (validatedIds !== undefined) args["p_request_ids"] = validatedIds;
      return invoke(rpc, "approve_offering_access_requests", args, (data) =>
        countSchema.parse(data),
      );
    },

    async rejectAccessRequests(offeringRouteKey, requestIds, decisionReason) {
      const args: OfferingAdminRpcArgs<"reject_offering_access_requests"> = {
        p_offering_route_key: validateOfferingRouteKey(offeringRouteKey),
      };
      const validatedIds = validateRequestIds(requestIds);
      if (validatedIds !== undefined) args["p_request_ids"] = validatedIds;
      if (decisionReason !== undefined)
        args["p_decision_reason"] = decisionReasonSchema.parse(decisionReason);
      return invoke(rpc, "reject_offering_access_requests", args, (data) =>
        countSchema.parse(data),
      );
    },
  };
}
