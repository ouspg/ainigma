import { AuthApiError } from "@supabase/supabase-js";
import { describe, expect, it } from "vite-plus/test";
import {
  authErrorFromLoginQuery,
  authFailureFromSupabaseError,
  loginAuthErrorForFailure,
  oauthRedirectErrorFromQuery,
} from "./errors";

describe("authentication failure classification", () => {
  it("does not turn an ordinary callback into an error", () => {
    expect(oauthRedirectErrorFromQuery(new URLSearchParams({ code: "oauth-code" }))).toBeNull();
    expect(authErrorFromLoginQuery(null)).toBeNull();
  });

  it("treats unexpected failures generically regardless of their description", () => {
    const confirmationFailure = oauthRedirectErrorFromQuery(
      new URLSearchParams({
        error: "server_error",
        error_code: "unexpected_failure",
        error_description: "Error sending confirmation email",
      }),
    );
    expect(confirmationFailure).toEqual({
      kind: "unrecognizedOAuthError",
      error: "server_error",
      code: "unexpected_failure",
    });
    expect(confirmationFailure && loginAuthErrorForFailure(confirmationFailure)).toBe(
      "signInFailed",
    );

    const other = oauthRedirectErrorFromQuery(
      new URLSearchParams({
        error: "server_error",
        error_code: "unexpected_failure",
        error_description: "Database unavailable",
      }),
    );
    expect(other).toEqual({
      kind: "unrecognizedOAuthError",
      error: "server_error",
      code: "unexpected_failure",
    });
    expect(other && loginAuthErrorForFailure(other)).toBe("signInFailed");
  });

  it("uses Supabase's provider-email code without depending on its prose", () => {
    const failure = oauthRedirectErrorFromQuery(
      new URLSearchParams({
        error: "access_denied",
        error_code: "provider_email_needs_verification",
        error_description: "An updated message from Supabase",
      }),
    );
    expect(failure).toEqual({ kind: "supabaseProviderEmailNeedsVerification" });
    expect(failure && loginAuthErrorForFailure(failure)).toBe("githubEmailUnverified");
  });

  it("classifies access denial without matching GitHub's description", () => {
    const failure = oauthRedirectErrorFromQuery(
      new URLSearchParams({
        error: "access_denied",
        error_description: "Authorization could not be completed.",
      }),
    );
    expect(failure).toEqual({ kind: "githubAuthorizationDenied" });
    expect(failure && loginAuthErrorForFailure(failure)).toBe("githubAuthorizationDenied");
  });

  it("classifies expired Supabase sessions by code and keeps unknown codes generic", () => {
    const expired = authFailureFromSupabaseError(
      new AuthApiError("Flow expired", 400, "flow_state_expired"),
    );
    expect(expired).toEqual({ kind: "supabaseSessionExpired", code: "flow_state_expired" });
    expect(loginAuthErrorForFailure(expired)).toBe("signInExpired");

    const unknown = authFailureFromSupabaseError(
      new AuthApiError("Service unavailable", 500, "unexpected_failure"),
    );
    expect(loginAuthErrorForFailure(unknown)).toBe("signInFailed");
    expect(authErrorFromLoginQuery("not_a_known_error")).toBe("signInFailed");
  });
});
