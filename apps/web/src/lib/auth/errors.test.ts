import { safeProtocolCode } from "../observability/request-tracing";
import { AuthApiError } from "@supabase/supabase-js";
import { describe, expect, it } from "vite-plus/test";
import {
  loginNoticesFromQuery,
  authFailureFromSupabaseError,
  loginNoticeForFailure,
  oauthRedirectErrorFromQuery,
} from "./errors";

describe("authentication failure classification", () => {
  it("parses both session notices and safe error notices centrally", () => {
    expect(
      loginNoticesFromQuery(
        new URLSearchParams({ reason: "session_invalid", error: "github_email_unverified" }),
      ),
    ).toEqual(["sessionInvalidated", "githubEmailUnverified"]);
    expect(loginNoticesFromQuery(new URLSearchParams({ reason: "unknown" }))).toEqual([]);
    expect(loginNoticesFromQuery(new URLSearchParams({ error: "session_invalid" }))).toEqual([
      "signInFailed",
    ]);
  });

  it("logs bounded protocol codes without reflecting secrets or free text", () => {
    expect(safeProtocolCode("unexpected_failure")).toBe("unexpected_failure");
    for (const value of [
      "https://provider.test/?token=secret",
      "eyJ.token.signature",
      "user@example.test",
      "a".repeat(100),
      "description\nsecret",
      null,
    ]) {
      expect(safeProtocolCode(value)).toBeUndefined();
    }
  });

  it("does not turn an ordinary callback into an error", () => {
    expect(oauthRedirectErrorFromQuery(new URLSearchParams({ code: "oauth-code" }))).toBeNull();
    expect(loginNoticesFromQuery(new URLSearchParams())).toEqual([]);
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
    expect(confirmationFailure && loginNoticeForFailure(confirmationFailure)).toBe("signInFailed");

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
    expect(other && loginNoticeForFailure(other)).toBe("signInFailed");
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
    expect(failure && loginNoticeForFailure(failure)).toBe("githubEmailUnverified");
  });

  it("classifies access denial without matching GitHub's description", () => {
    const failure = oauthRedirectErrorFromQuery(
      new URLSearchParams({
        error: "access_denied",
        error_description: "Authorization could not be completed.",
      }),
    );
    expect(failure).toEqual({ kind: "githubAuthorizationDenied" });
    expect(failure && loginNoticeForFailure(failure)).toBe("githubAuthorizationDenied");
  });

  it("classifies expired Supabase sessions by code and keeps unknown codes generic", () => {
    const expired = authFailureFromSupabaseError(
      new AuthApiError("Flow expired", 400, "flow_state_expired"),
    );
    expect(expired).toEqual({ kind: "supabaseSessionExpired", code: "flow_state_expired" });
    expect(loginNoticeForFailure(expired)).toBe("signInExpired");

    const unknown = authFailureFromSupabaseError(
      new AuthApiError("Service unavailable", 500, "unexpected_failure"),
    );
    expect(loginNoticeForFailure(unknown)).toBe("signInFailed");
    expect(loginNoticesFromQuery(new URLSearchParams({ error: "not_a_known_error" }))).toEqual([
      "signInFailed",
    ]);
  });
});
