import { AuthApiError, AuthSessionMissingError } from "@supabase/supabase-js";
import { describe, expect, it } from "vite-plus/test";
import { isProfileProvisioningError, isSessionInvalidatingError } from "./session-errors";

describe("session failure boundaries", () => {
  it("invalidates missing sessions and revoked refresh tokens", () => {
    expect(isSessionInvalidatingError(new AuthSessionMissingError())).toBe(true);
    expect(
      isSessionInvalidatingError(new AuthApiError("Revoked", 400, "refresh_token_already_used")),
    ).toBe(true);
  });

  it("recognizes database authentication failures, including wrapped causes", () => {
    const error = { code: "PT401", message: "authentication_required" };
    expect(isSessionInvalidatingError(error)).toBe(true);
    expect(isSessionInvalidatingError(new Error("RPC failed", { cause: error }))).toBe(true);
  });

  it("preserves valid sessions when an application profile needs provisioning", () => {
    const error = new Error("RPC failed", {
      cause: { code: "PT403", message: "profile_not_provisioned" },
    });
    expect(isProfileProvisioningError(error)).toBe(true);
    expect(isSessionInvalidatingError(error)).toBe(false);
    expect(isProfileProvisioningError({ code: "PT403", message: "course_access_required" })).toBe(
      false,
    );
  });

  it("preserves sessions on outages, clock skew, and unrelated authorization failures", () => {
    for (const error of [
      new AuthApiError("Unavailable", 503, "unexpected_failure"),
      { code: "PGRST303", message: "JWT issued at future" },
      { code: "PT403", message: "course_access_required" },
      { code: "PT401", message: "unrelated_error" },
      null,
    ])
      expect(isSessionInvalidatingError(error)).toBe(false);
  });
});
