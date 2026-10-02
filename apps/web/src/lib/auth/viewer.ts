import { type SupabaseClient } from "@supabase/supabase-js";
import type { Database } from "@ainigma/supabase-types/public";
import { isSessionInvalidatingError } from "./session-errors";

const SUPABASE_AUTH_COOKIE_PATTERN = /(?:^|;\s*)sb-[^=;]*-auth-token(?:\.\d+)?=/;

export function requestHasSupabaseAuthCookie(request: Request): boolean {
  return SUPABASE_AUTH_COOKIE_PATTERN.test(request.headers.get("Cookie") ?? "");
}

class AuthVerificationUnavailableError extends Error {
  constructor(cause: unknown) {
    super("Authentication verification is temporarily unavailable.", { cause });
    this.name = "AuthVerificationUnavailableError";
  }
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
    if (isSessionInvalidatingError(result.error)) return null;
    throw new AuthVerificationUnavailableError(result.error);
  }

  const subject = result.data?.claims?.sub;
  return typeof subject === "string" && subject.length > 0 ? subject : null;
}
