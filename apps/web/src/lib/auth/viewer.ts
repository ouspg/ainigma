import { isAuthError, isAuthSessionMissingError, type SupabaseClient } from "@supabase/supabase-js";
import type { Database } from "@ainigma/supabase-types/public";

const invalidSessionCodes = new Set([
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

class AuthVerificationUnavailableError extends Error {
  constructor(cause: unknown) {
    super("Authentication verification is temporarily unavailable.", { cause });
    this.name = "AuthVerificationUnavailableError";
  }
}

function isInvalidSession(error: unknown): boolean {
  return (
    isAuthSessionMissingError(error) ||
    (isAuthError(error) &&
      (error.status === 401 || (error.code !== undefined && invalidSessionCodes.has(error.code))))
  );
}

/** Return a verified subject, null for no/invalid session, and throw for operational failures. */
export async function loadVerifiedUserId(
  supabase: SupabaseClient<Database>,
): Promise<string | null> {
  let result: Awaited<ReturnType<typeof supabase.auth.getClaims>>;
  try {
    result = await supabase.auth.getClaims();
  } catch (error) {
    throw new AuthVerificationUnavailableError(error);
  }

  if (result.error) {
    if (isInvalidSession(result.error)) return null;
    throw new AuthVerificationUnavailableError(result.error);
  }

  const subject = result.data?.claims?.sub;
  return typeof subject === "string" && subject.length > 0 ? subject : null;
}
