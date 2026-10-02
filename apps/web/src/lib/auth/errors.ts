import type { AuthError as SupabaseAuthError } from "@supabase/supabase-js";

/** Stable, user-facing codes carried from the auth endpoints to the login page. */
export const loginNoticeQueryValues = {
  githubEmailUnverified: "github_email_unverified",
  githubAuthorizationDenied: "github_authorization_denied",
  signInExpired: "sign_in_expired",
  signInFailed: "sign_in_failed",
  sessionInvalidated: "session_invalid",
} as const;

export type LoginNotice = keyof typeof loginNoticeQueryValues;

/** Failures reported to our callback by Supabase Auth or its GitHub provider. */
export type OAuthRedirectError =
  | { readonly kind: "supabaseProviderEmailNeedsVerification" }
  | { readonly kind: "githubAuthorizationDenied" }
  | {
      readonly kind: "unrecognizedOAuthError";
      readonly error: string | null;
      readonly code: string | null;
    };

export type AuthFailure =
  | OAuthRedirectError
  | {
      readonly kind: "supabaseSessionExpired";
      readonly code: "flow_state_expired" | "flow_state_not_found" | "otp_expired";
    }
  | {
      readonly kind: "unrecognizedSupabaseAuthError";
      readonly code: SupabaseAuthError["code"];
      readonly name: SupabaseAuthError["name"];
    }
  | { readonly kind: "missingCallbackCredential" }
  | { readonly kind: "missingAuthorizationUrl" };

/** OAuth `error_code` is a query-string value, never a numeric HTTP status. */
export function oauthRedirectErrorFromQuery(
  searchParams: URLSearchParams,
): OAuthRedirectError | null {
  const error = searchParams.get("error");
  const code = searchParams.get("error_code");

  if (error === null && code === null && !searchParams.has("error_description")) return null;

  if (code === "provider_email_needs_verification") {
    return { kind: "supabaseProviderEmailNeedsVerification" };
  }

  // GoTrue forwards provider OAuth errors without a Supabase `error_code`.
  // This only tells us authorization was not granted, not why.
  if (error === "access_denied" && code === null) {
    return { kind: "githubAuthorizationDenied" };
  }

  return { kind: "unrecognizedOAuthError", error, code };
}

export function authFailureFromSupabaseError(error: SupabaseAuthError): AuthFailure {
  switch (error.code) {
    case "flow_state_expired":
      return { kind: "supabaseSessionExpired", code: "flow_state_expired" };
    case "flow_state_not_found":
      return { kind: "supabaseSessionExpired", code: "flow_state_not_found" };
    case "otp_expired":
      return { kind: "supabaseSessionExpired", code: "otp_expired" };
    default:
      return { kind: "unrecognizedSupabaseAuthError", code: error.code, name: error.name };
  }
}

function assertNever(value: never): never {
  throw new Error(`Unhandled auth failure: ${String(value)}`);
}

/** The only place that decides which safe message an auth failure displays. */
export function loginNoticeForFailure(failure: AuthFailure): LoginNotice {
  switch (failure.kind) {
    case "supabaseProviderEmailNeedsVerification":
      return "githubEmailUnverified";
    case "githubAuthorizationDenied":
      return "githubAuthorizationDenied";
    case "supabaseSessionExpired":
      return "signInExpired";
    case "unrecognizedOAuthError":
    case "unrecognizedSupabaseAuthError":
    case "missingCallbackCredential":
    case "missingAuthorizationUrl":
      return "signInFailed";
    default:
      return assertNever(failure);
  }
}

export function loginNoticesFromQuery(params: URLSearchParams): LoginNotice[] {
  const notices: LoginNotice[] = [];
  if (params.get("reason") === loginNoticeQueryValues.sessionInvalidated) {
    notices.push("sessionInvalidated");
  }
  const error = params.get("error");
  if (error !== null) {
    const known = (Object.keys(loginNoticeQueryValues) as LoginNotice[]).find(
      (notice) => notice !== "sessionInvalidated" && loginNoticeQueryValues[notice] === error,
    );
    notices.push(known ?? "signInFailed");
  }
  return notices;
}
