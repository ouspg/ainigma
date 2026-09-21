import {
  isAuthError,
  isAuthSessionMissingError,
  type PostgrestError,
} from "@supabase/supabase-js";

const invalidSessionAuthCodes = [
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
] as const;

export type InvalidSessionAuthCode = (typeof invalidSessionAuthCodes)[number];

function isInvalidSessionAuthCode(code: string): code is InvalidSessionAuthCode {
  return invalidSessionAuthCodes.some((expected) => expected === code);
}

const sessionInvalidatingRpcErrors = [
  { code: "PT401", message: "authentication_required" },
  { code: "PT403", message: "profile_not_provisioned" },
] as const satisfies ReadonlyArray<Pick<PostgrestError, "code" | "message">>;

export type SessionInvalidatingRpcError =
  (typeof sessionInvalidatingRpcErrors)[number];

function isRpcError(
  value: unknown,
): value is Pick<PostgrestError, "code" | "message"> {
  return (
    typeof value === "object" &&
    value !== null &&
    "code" in value &&
    typeof value.code === "string" &&
    "message" in value &&
    typeof value.message === "string"
  );
}

/** Errors that mean the browser session cannot be used by the application anymore. */
export function isSessionInvalidatingError(error: unknown): boolean {
  if (
    isAuthSessionMissingError(error) ||
    (isAuthError(error) &&
      (error.status === 401 ||
        (error.code !== undefined && isInvalidSessionAuthCode(error.code))))
  ) {
    return true;
  }

  const candidate = isRpcError(error)
    ? error
    : error instanceof Error
      ? error.cause
      : null;
  return (
    isRpcError(candidate) &&
    sessionInvalidatingRpcErrors.some(
      (expected) =>
        expected.code === candidate.code &&
        expected.message === candidate.message,
    )
  );
}
