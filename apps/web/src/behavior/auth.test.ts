import { describe, expect, it, vi } from "vite-plus/test";
// The harness registers the module doubles, so it is imported before application code.
import {
  emitSupabaseCacheHeaders,
  endpointContext,
  expectPrivate,
  origin,
  runEndpoint,
  supabase,
  useBehaviorHarness,
} from "./harness";
import { AuthApiError } from "@supabase/supabase-js";
import { routes } from "../lib/routes";
import { GET as finishAuthentication } from "../pages/auth/callback";
import { POST as signOut } from "../pages/auth/sign-out";
import { POST as startAuthentication } from "../pages/auth/start";

useBehaviorHarness();

describe("auth protocol behavior baseline", () => {
  it("starts OAuth with a same-origin callback and a safe next path", async () => {
    vi.stubEnv("PUBLIC_SUPABASE_URL", "https://api.example.test");
    vi.stubEnv("PUBLIC_SUPABASE_PUBLISHABLE_KEY", "publishable-test-key");
    supabase.auth.signInWithOAuth.mockResolvedValue({
      data: {
        url: "http://192.168.1.144:8000/auth/v1/authorize?provider=github&code_challenge=test",
      },
      error: null,
    });

    const response = await runEndpoint(
      startAuthentication,
      routes.authStart.pattern,
      endpointContext("/auth/start", {
        method: "POST",
        headers: { Origin: origin },
        body: new URLSearchParams({ next: "/activity/?view=recent" }),
      }),
    );

    expect(response.status).toBe(303);
    expect(response.headers.get("Location")).toBe(
      "https://api.example.test/auth/v1/authorize?provider=github&code_challenge=test",
    );
    expectPrivate(response);
    expect(supabase.auth.signInWithOAuth).toHaveBeenCalledWith({
      provider: "github",
      options: {
        redirectTo: `${origin}/auth/callback?next=%2Factivity%2F%3Fview%3Drecent&locale=en`,
      },
    });
  });

  it("exchanges an auth callback code and redirects to the safe destination", async () => {
    supabase.auth.exchangeCodeForSession.mockImplementation(async () => {
      emitSupabaseCacheHeaders();
      return { error: null };
    });
    const response = await runEndpoint(
      finishAuthentication,
      routes.authCallback.pattern,
      endpointContext("/auth/callback?code=oauth-code&next=%2Fdesk%2F", {
        method: "GET",
      }),
    );

    expect(response.status).toBe(302);
    expect(response.headers.get("Location")).toBe("/desk/");
    expectPrivate(response);
    expect(response.headers.get("Expires")).toBe("0");
    expect(response.headers.get("Pragma")).toBe("no-cache");
    expect(supabase.auth.exchangeCodeForSession).toHaveBeenCalledWith("oauth-code");
  });

  it("handles an upstream OAuth failure before attempting to exchange a callback code", async () => {
    const query = new URLSearchParams({
      code: "must-not-be-exchanged",
      error: "server_error",
      error_code: "unexpected_failure",
      error_description: "Error sending confirmation email",
      next: "/courses/security-fundamentals/",
    });
    const response = await runEndpoint(
      finishAuthentication,
      routes.authCallback.pattern,
      endpointContext(`/auth/callback?${query}`, { method: "GET" }),
    );

    expect(response.status).toBe(302);
    expect(response.headers.get("Location")).toBe(
      "/login/?next=%2Fcourses%2Fsecurity-fundamentals%2F&error=sign_in_failed",
    );
    expect(supabase.auth.exchangeCodeForSession).not.toHaveBeenCalled();
  });

  it("does not present an unknown upstream failure as an unverified GitHub email", async () => {
    const query = new URLSearchParams({
      error: "server_error",
      error_code: "unexpected_failure",
      error_description: "Database unavailable",
      next: "https://external.example/",
    });
    const response = await runEndpoint(
      finishAuthentication,
      routes.authCallback.pattern,
      endpointContext(`/auth/callback?${query}`, { method: "GET" }),
    );

    expect(response.headers.get("Location")).toBe("/login/?next=%2Fdesk%2F&error=sign_in_failed");
  });

  it("treats a callback with no credentials or upstream error as a malformed response", async () => {
    const response = await runEndpoint(
      finishAuthentication,
      routes.authCallback.pattern,
      endpointContext("/auth/callback?next=%2Factivity%2F", { method: "GET" }),
    );

    expect(response.headers.get("Location")).toBe(
      "/login/?next=%2Factivity%2F&error=sign_in_failed",
    );
    expect(supabase.auth.exchangeCodeForSession).not.toHaveBeenCalled();
  });

  it("shows a restart message for an expired Supabase code exchange", async () => {
    supabase.auth.exchangeCodeForSession.mockResolvedValue({
      error: new AuthApiError("Flow expired", 400, "flow_state_expired"),
    });
    const response = await runEndpoint(
      finishAuthentication,
      routes.authCallback.pattern,
      endpointContext("/auth/callback?code=expired-code&next=%2Fdesk%2F", { method: "GET" }),
    );

    expect(response.headers.get("Location")).toBe("/login/?next=%2Fdesk%2F&error=sign_in_expired");
  });

  it("shows a generic failure if OAuth initiation returns no authorization URL", async () => {
    supabase.auth.signInWithOAuth.mockResolvedValue({ data: { url: null }, error: null });
    const response = await runEndpoint(
      startAuthentication,
      routes.authStart.pattern,
      endpointContext("/auth/start", {
        method: "POST",
        headers: { Origin: origin },
        body: new URLSearchParams({ next: "/activity/" }),
      }),
    );

    expect(response.status).toBe(303);
    expect(response.headers.get("Location")).toBe(
      "/login/?next=%2Factivity%2F&error=sign_in_failed",
    );
  });

  it("idempotently signs out only the current session through a same-origin JSON endpoint", async () => {
    supabase.auth.signOut.mockImplementation(async () => {
      emitSupabaseCacheHeaders();
      return { error: null };
    });
    const response = await runEndpoint(
      signOut,
      routes.authSignOut.pattern,
      endpointContext("/auth/sign-out", {
        method: "POST",
        headers: { Origin: origin, "Content-Type": "application/json" },
        body: "{}",
      }),
    );

    expect(response.status).toBe(200);
    expectPrivate(response);
    expect(response.headers.get("Expires")).toBe("0");
    expect(response.headers.get("Pragma")).toBe("no-cache");
    await expect(response.json()).resolves.toEqual({ signedOut: true });
    expect(supabase.auth.getClaims).not.toHaveBeenCalled();
    expect(supabase.auth.signOut).toHaveBeenCalledWith({ scope: "local" });
  });

  it("signs out through a same-origin form and redirects only to a safe local path", async () => {
    supabase.auth.signOut.mockImplementation(async () => {
      emitSupabaseCacheHeaders();
      return { error: null };
    });
    const response = await runEndpoint(
      signOut,
      routes.authSignOut.pattern,
      endpointContext("/auth/sign-out", {
        method: "POST",
        headers: { Origin: origin },
        body: new URLSearchParams({ returnTo: "//attacker.example" }),
      }),
    );

    expect(response.status).toBe(303);
    expect(response.headers.get("Location")).toBe("/");
    expectPrivate(response);
    expect(response.headers.get("Expires")).toBe("0");
    expect(response.headers.get("Pragma")).toBe("no-cache");
    expect(supabase.auth.getClaims).not.toHaveBeenCalled();
    expect(supabase.auth.signOut).toHaveBeenCalledWith({ scope: "local" });
  });
});
