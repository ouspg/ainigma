import { execFileSync } from "node:child_process";
import { fileURLToPath } from "node:url";
import type { APIContext, AstroCookies } from "astro";
import { createClient, type SupabaseClient } from "@supabase/supabase-js";
import { afterEach, describe, expect, it, vi } from "vite-plus/test";
import type { Database } from "@ainigma/supabase-types/public";
import { localAuthPersonaRecords } from "../../dev/dev-local-auth.generated";
import { loadVerifiedUserId } from "../auth/viewer";
import { withFetchTimeout } from "../http/fetch-timeout";
import { loadParticipantActivityPage, loadLearningSnapshot } from "../learning/repository";
import { initializeRequestPipeline, requestPipelineState } from "../middleware/request-state";
import { resolveAppRoute, routes } from "../routes";
import { applySupabaseResponseHeaders } from "./response-headers";

// Requires the existing local Supabase stack; never starts or resets services.
// Run from apps/web: AINIGMA_AUTH_INTEGRATION=1 vp test src/lib/supabase/session.integration.test.ts
describe.runIf(process.env.AINIGMA_AUTH_INTEGRATION === "1")("real SSR session lifecycle", () => {
  let sessionClient: SupabaseClient<Database> | undefined;

  afterEach(async () => {
    vi.useRealTimers();
    try {
      if (sessionClient) {
        const { error } = await sessionClient.auth.signOut({ scope: "local" });
        if (error) throw new Error("Integration session cleanup failed.");
      }
    } finally {
      sessionClient = undefined;
      vi.unstubAllGlobals();
      vi.unstubAllEnvs();
      vi.resetModules();
    }
  });

  it("rotates once and shares the verified session, data and sign-out across rewrites", async () => {
    const projectRoot = fileURLToPath(new URL("../../../../../", import.meta.url));
    const status = JSON.parse(
      execFileSync(`${projectRoot}node_modules/.bin/supabase`, ["status", "-o", "json"], {
        cwd: projectRoot,
        encoding: "utf8",
        timeout: 15_000,
        stdio: ["ignore", "pipe", "pipe"],
      }),
    ) as Record<string, string>;
    const api = new URL(status.API_URL!);
    if (api.hostname !== "127.0.0.1" || api.protocol !== "http:") {
      throw new Error("Integration authentication must use the local Supabase stack.");
    }
    vi.stubEnv("PUBLIC_SUPABASE_URL", api.origin);
    vi.stubEnv("PUBLIC_SUPABASE_PUBLISHABLE_KEY", status.PUBLISHABLE_KEY!);
    vi.stubEnv("SUPABASE_INTERNAL_URL", api.origin);

    const nativeFetch = globalThis.fetch;
    const calls: string[] = [];
    const cookieWrites: Array<{ value: string; options: Record<string, unknown> }> = [];
    const cookies = new Map<string, string>();
    let expireBrowserSession = false;
    vi.stubGlobal("fetch", async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = new URL(input instanceof Request ? input.url : input.toString());
      calls.push(`${url.pathname}${url.search}`);
      const response = await nativeFetch(input, init);
      // Advance only the SDK clock to force a real refresh of an Auth-issued
      // session; restore it before processing the newly issued token.
      if (expireBrowserSession && url.pathname === "/auth/v1/token") {
        expireBrowserSession = false;
        vi.useRealTimers();
      }
      return response;
    });
    vi.resetModules();
    const { getServerSupabaseClient } = await import("./server");
    const context = (cookieHeader = "") => {
      const value = {
        locals: {},
        request: new Request("https://ainigma.test/desk/", {
          headers: { Cookie: cookieHeader },
        }),
        cookies: {
          set(name: string, cookieValue: string, options: Record<string, unknown>) {
            cookies.set(name, cookieValue);
            cookieWrites.push({ value: cookieValue, options });
          },
        } as unknown as AstroCookies,
      } as APIContext;
      initializeRequestPipeline(value, resolveAppRoute(routes.desk.pattern, {}, "GET"));
      return value;
    };

    const persona = localAuthPersonaRecords.memberCourseA;
    const admin = createClient<Database>(api.origin, status.SERVICE_ROLE_KEY!, {
      auth: { persistSession: false, autoRefreshToken: false },
      global: { fetch: withFetchTimeout(nativeFetch, 10_000) },
    });
    const link = await admin.auth.admin.generateLink({ type: "magiclink", email: persona.email });
    if (link.error || link.data.user.id !== persona.userId) {
      throw new Error("Unable to authenticate the expected seeded persona.");
    }
    sessionClient = getServerSupabaseClient(context());
    const login = await sessionClient.auth.verifyOtp({
      token_hash: link.data.properties.hashed_token,
      type: "magiclink",
    });
    if (login.error || !login.data.session?.expires_at) {
      throw new Error("Real magic-link verification failed.");
    }
    const originalRefreshToken = login.data.session.refresh_token;
    const request = context(
      [...cookies].map(([name, value]) => `${name}=${encodeURIComponent(value)}`).join("; "),
    );
    calls.length = 0;
    cookieWrites.length = 0;
    vi.useFakeTimers({ toFake: ["Date"] });
    vi.setSystemTime((login.data.session.expires_at + 1) * 1000);
    expireBrowserSession = true;
    sessionClient = getServerSupabaseClient(request);

    expect(await loadVerifiedUserId(sessionClient)).toBe(persona.userId);
    const rotated = await sessionClient.auth.getSession();
    expect(rotated.error).toBeNull();
    expect(rotated.data.session?.refresh_token !== originalRefreshToken).toBe(true);
    expect(calls.filter((call) => call.startsWith("/auth/v1/token?"))).toHaveLength(1);
    expect(cookieWrites.length > 0).toBe(true);
    expect(cookieWrites.every(({ options }) => options.httpOnly && options.secure)).toBe(true);

    const snapshot = await loadLearningSnapshot(sessionClient);
    const initialPage = await loadParticipantActivityPage(sessionClient, snapshot, null);
    expect(initialPage.activity).toBe(snapshot.activity);
    expect(typeof snapshot.activityHasMore).toBe("boolean");
    expect(calls.filter((call) => call.startsWith("/rest/v1/rpc/list_my_activity"))).toHaveLength(
      0,
    );

    request.locals.routeContext = { kind: "public" };
    initializeRequestPipeline(
      request,
      resolveAppRoute(routes.status.pattern, { code: "503" }, "GET"),
    );
    expect(getServerSupabaseClient(request) === sessionClient).toBe(true);
    expect(request.locals.routeContext).toBeUndefined();
    const profile = await sessionClient.rpc("get_my_profile");
    expect(profile.error).toBeNull();
    const response = new Response(null);
    applySupabaseResponseHeaders(response, requestPipelineState(request).supabaseResponseHeaders);
    expect(response.headers.get("Cache-Control")).toContain("no-store");
    expect(response.headers.get("Pragma")).toBe("no-cache");
    expect(calls.filter((call) => call.startsWith("/auth/v1/token?"))).toHaveLength(1);

    const signOut = await getServerSupabaseClient(request).auth.signOut({ scope: "local" });
    expect(signOut.error).toBeNull();
    expect(cookieWrites.some(({ value }) => value === "")).toBe(true);
    expect(await loadVerifiedUserId(sessionClient)).toBeNull();
  }, 30_000);
});
