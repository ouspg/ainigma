import { isAuthError, isAuthSessionMissingError } from "@supabase/supabase-js";
import { rpcError } from "../supabase/rpc-error";

const invalidSessionAuthCodes = new Set<string>([
  "bad_jwt",
  "invalid_jwt",
  "no_authorization",
  "refresh_token_already_used",
  "refresh_token_not_found",
  "session_expired",
  "session_not_found",
  "unexpected_audience",
  "user_banned",
  "user_not_found",
]);

/** A valid Auth user whose application identity needs operational reconciliation. */
export function isProfileProvisioningError(error: unknown): boolean {
  const candidate = rpcError(error);
  return candidate?.code === "PT403" && candidate.message === "profile_not_provisioned";
}

/** Errors that establish an absent or invalid browser session. */
export function isSessionInvalidatingError(error: unknown): boolean {
  if (
    isAuthSessionMissingError(error) ||
    (isAuthError(error) &&
      (error.status === 401 ||
        (error.code !== undefined && invalidSessionAuthCodes.has(error.code))))
  ) {
    return true;
  }

  const candidate = rpcError(error);
  return candidate?.code === "PT401" && candidate.message === "authentication_required";
}
