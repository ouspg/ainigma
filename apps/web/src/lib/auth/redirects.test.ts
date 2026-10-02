import { describe, expect, it, vi } from "vite-plus/test";
import { redirectAuthFailure, safeInternalPath, safeNextPath, signInPath } from "./redirects";

describe("authentication redirects", () => {
  it("localizes failure redirects and logs only protocol identifiers", () => {
    const warn = vi.spyOn(console, "warn").mockImplementation(() => undefined);
    const response = redirectAuthFailure(
      {
        locals: { traceId: "trace-1" },
        redirect: (location, status = 302) =>
          new Response(null, { status, headers: { Location: location } }),
      },
      {
        kind: "unrecognizedOAuthError",
        error: "server_error",
        code: "https://provider.test/?secret=hidden",
      },
      "/fi/desk/",
      "fi",
    );
    expect(response.headers.get("Location")).toBe(
      "/fi/login/?next=%2Ffi%2Fdesk%2F&error=sign_in_failed",
    );
    expect(warn).toHaveBeenCalledWith(
      "[ainigma auth]",
      expect.objectContaining({
        event: "auth.failure",
        trace_id: "trace-1",
        oauth_error: "server_error",
        auth_code: undefined,
      }),
    );
    expect(JSON.stringify(warn.mock.calls)).not.toContain("hidden");
    warn.mockRestore();
  });

  it("accepts only same-origin relative destinations", () => {
    expect(safeNextPath("/courses/security-fundamentals/?tab=map")).toBe(
      "/courses/security-fundamentals/?tab=map",
    );
    expect(safeNextPath("https://example.com")).toBe("/desk/");
    expect(safeNextPath("//example.com/path")).toBe("/desk/");
    expect(safeNextPath(undefined)).toBe("/desk/");
  });

  it("uses the caller's safe fallback for a rejected internal path", () => {
    expect(safeInternalPath("/fi/?signed-out=true", "/")).toBe("/fi/?signed-out=true");
    expect(safeInternalPath("//attacker.example", "/")).toBe("/");
    expect(safeInternalPath("/\\attacker.example", "/")).toBe("/");
    expect(safeInternalPath("https://attacker.example", "/")).toBe("/");
  });

  it("builds localized login redirects without allowing an external next URL", () => {
    expect(signInPath("en", new URL("https://ainigma.test/desk/?week=4"))).toBe(
      "/login/?next=%2Fdesk%2F%3Fweek%3D4",
    );
    expect(signInPath("fi", new URL("https://ainigma.test/fi/activity/"))).toBe(
      "/fi/login/?next=%2Ffi%2Factivity%2F",
    );
  });
});
