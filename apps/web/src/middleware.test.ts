import type { APIContext, AstroCookies } from "astro";
import { beforeEach, describe, expect, it, vi } from "vite-plus/test";

const dependencies = vi.hoisted(() => ({
  createServerSupabaseClient: vi.fn(),
  getClaims: vi.fn(),
  signOut: vi.fn(),
}));

vi.mock("./lib/supabase/server", () => ({
  createServerSupabaseClient: dependencies.createServerSupabaseClient,
}));

// Generic Vite tests do not install Astro's virtual-module alias.
vi.mock("astro:middleware", async () => import("astro/virtual-modules/middleware.js"));

import { PRIVATE_NO_STORE_CACHE_CONTROL } from "./lib/http/response-cache";
import { requestPipelineState } from "./lib/middleware/request-state";
import { routes } from "./lib/routes";
import { onRequest } from "./middleware";

const origin = "https://example.test";
const offeringKey = "security-fundamentals-2026-spring";
const traceId = "11111111111111111111111111111111";
const traceparent = `00-${traceId}-2222222222222222-01`;

interface ContextOptions {
  readonly path: string;
  readonly pattern: string;
  readonly params?: Record<string, string | undefined>;
  readonly method?: string;
  readonly headers?: HeadersInit;
  readonly locals?: App.Locals;
  readonly rewrite?: APIContext["rewrite"];
}

function createContext({
  path,
  pattern,
  params = {},
  method = "GET",
  headers = {},
  locals = {},
  rewrite,
}: ContextOptions): APIContext {
  const url = new URL(path, origin);
  return {
    cookies: {} as AstroCookies,
    currentLocale: "en",
    isPrerendered: false,
    locals,
    params,
    redirect(location: string, status = 302) {
      return new Response(null, { status, headers: { Location: location } });
    },
    request: new Request(url, {
      method,
      headers: { traceparent, ...headers },
    }),
    rewrite: rewrite ?? (async () => new Response("Not found", { status: 404 })),
    routePattern: pattern,
    url,
  } as APIContext;
}

async function run(
  context: APIContext,
  next = vi.fn(async () => new Response("rendered")),
): Promise<Response> {
  const response = await onRequest(context, next);
  if (!response) throw new Error("The request pipeline returned no response");
  return response;
}

function traceEvents(spy: { readonly mock: { readonly calls: readonly (readonly unknown[])[] } }) {
  return spy.mock.calls.map((call: readonly unknown[]) => call[1]).filter(Boolean);
}

beforeEach(() => {
  vi.clearAllMocks();
  dependencies.getClaims.mockResolvedValue({ data: { claims: null }, error: null });
  dependencies.signOut.mockResolvedValue({ error: null });
  dependencies.createServerSupabaseClient.mockReturnValue({
    auth: { getClaims: dependencies.getClaims, signOut: dependencies.signOut },
  });
});

describe("ordered request middleware", () => {
  it("leaves public caching unchanged and applies private endpoint caching", async () => {
    vi.spyOn(console, "info").mockImplementation(() => undefined);
    const publicContext = createContext({ path: "/about/", pattern: routes.about.pattern });
    const publicResponse = await run(publicContext);
    const endpointResponse = await run(
      createContext({
        path: `/api/courses/${offeringKey}/challenge`,
        pattern: routes.courseChallenge.pattern,
        params: { offering: offeringKey },
      }),
    );

    expect(publicResponse.headers.get("Cache-Control")).toBeNull();
    expect(publicContext.locals.routeContext).toEqual({ kind: "public" });
    expect(endpointResponse.headers.get("Cache-Control")).toBe(PRIVATE_NO_STORE_CACHE_CONTROL);
    expect(dependencies.createServerSupabaseClient).not.toHaveBeenCalled();
  });

  it("loads one request-scoped viewer before enforcing learner access", async () => {
    vi.spyOn(console, "info").mockImplementation(() => undefined);
    const next = vi.fn(async () => new Response("unexpected"));
    const response = await run(
      createContext({
        path: "/desk/",
        pattern: routes.desk.pattern,
        headers: { Cookie: "sb-project-ref-auth-token=present" },
      }),
      next,
    );

    expect(response.status).toBe(302);
    expect(response.headers.get("Location")).toBe("/login/?next=%2Fdesk%2F&reason=session_invalid");
    expect(response.headers.get("Cache-Control")).toBe(PRIVATE_NO_STORE_CACHE_CONTROL);
    expect(dependencies.createServerSupabaseClient).toHaveBeenCalledOnce();
    expect(dependencies.getClaims).toHaveBeenCalledOnce();
    expect(dependencies.signOut).toHaveBeenCalledWith({ scope: "local" });
    expect(next).not.toHaveBeenCalled();
  });

  it("assumes anonymous when no Supabase auth cookie is present", async () => {
    vi.spyOn(console, "info").mockImplementation(() => undefined);
    const response = await run(createContext({ path: "/desk/", pattern: routes.desk.pattern }));

    expect(response.status).toBe(302);
    expect(response.headers.get("Location")).toBe("/login/?next=%2Fdesk%2F");
    expect(dependencies.createServerSupabaseClient).toHaveBeenCalledOnce();
    expect(dependencies.getClaims).not.toHaveBeenCalled();
  });

  it("merges Supabase refresh headers into an authenticated page response", async () => {
    vi.spyOn(console, "info").mockImplementation(() => undefined);
    dependencies.createServerSupabaseClient.mockImplementation((context: APIContext) => ({
      auth: {
        getClaims: async () => {
          const pending = requestPipelineState(context).supabaseResponseHeaders;
          pending.set("Cache-Control", "private, no-cache, no-store, must-revalidate, max-age=0");
          pending.set("Expires", "0");
          pending.set("Pragma", "no-cache");
          return { data: { claims: { sub: "user-1" } }, error: null };
        },
      },
    }));

    const response = await run(
      createContext({
        path: "/login/?next=%2Fdesk%2F",
        pattern: routes.login.pattern,
        headers: { Cookie: "sb-project-ref-auth-token=present" },
      }),
    );

    expect(response.status).toBe(302);
    expect(response.headers.get("Location")).toBe("/desk/");
    expect(response.headers.get("Cache-Control")).toBe(PRIVATE_NO_STORE_CACHE_CONTROL);
    expect(response.headers.get("Expires")).toBe("0");
    expect(response.headers.get("Pragma")).toBe("no-cache");
  });

  it("rejects unsupported endpoint methods before entering the endpoint", async () => {
    vi.spyOn(console, "info").mockImplementation(() => undefined);
    const next = vi.fn(async () => new Response("unexpected"));
    const response = await run(
      createContext({
        path: `/api/courses/${offeringKey}/challenge`,
        pattern: routes.courseChallenge.pattern,
        params: { offering: offeringKey },
        method: "DELETE",
      }),
      next,
    );

    expect(response.status).toBe(405);
    expect(response.headers.get("Allow")).toBe("GET, HEAD, POST");
    expect(response.headers.get("Cache-Control")).toBe(PRIVATE_NO_STORE_CACHE_CONTROL);
    expect(next).not.toHaveBeenCalled();
    expect(dependencies.createServerSupabaseClient).not.toHaveBeenCalled();
  });

  it("rewrites invalid page parameters before loading a viewer or rendering", async () => {
    vi.spyOn(console, "info").mockImplementation(() => undefined);
    const next = vi.fn(async () => new Response("unexpected"));
    const rewrite = vi.fn(async () => new Response("Not found", { status: 404 }));
    const response = await run(
      createContext({
        path: "/courses/invalid%20offering/",
        pattern: routes.course.pattern,
        params: { offering: "invalid offering" },
        rewrite,
      }),
      next,
    );

    expect(response.status).toBe(404);
    expect(response.headers.get("Cache-Control")).toBe(PRIVATE_NO_STORE_CACHE_CONTROL);
    expect(rewrite).toHaveBeenCalledOnce();
    expect(next).not.toHaveBeenCalled();
    expect(dependencies.createServerSupabaseClient).not.toHaveBeenCalled();
  });

  it("fails closed when Astro selects an application route without a contract", async () => {
    const info = vi.spyOn(console, "info").mockImplementation(() => undefined);
    const error = vi.spyOn(console, "error").mockImplementation(() => undefined);
    const next = vi.fn(async () => new Response("unexpected"));
    const response = await run(createContext({ path: "/new-page/", pattern: "/new-page" }), next);

    expect(response.status).toBe(500);
    expect(response.headers.get("Cache-Control")).toBe(PRIVATE_NO_STORE_CACHE_CONTROL);
    expect(response.headers.get("X-Request-ID")).toBe(traceId);
    expect(next).not.toHaveBeenCalled();
    expect(error).toHaveBeenCalledWith(
      "[ainigma routing]",
      expect.objectContaining({ event: "route.unregistered", route_pattern: "/new-page" }),
    );
    expect(traceEvents(info)).toEqual([
      expect.objectContaining({ event: "request.start", route: "unregistered" }),
      expect.objectContaining({ event: "request.complete", route: "unregistered" }),
    ]);
  });

  it("traces API endpoints by their contract name", async () => {
    const info = vi.spyOn(console, "info").mockImplementation(() => undefined);
    const response = await run(
      createContext({
        path: `/api/courses/${offeringKey}/challenge`,
        pattern: routes.courseChallenge.pattern,
        params: { offering: offeringKey },
      }),
    );

    expect(response.headers.get("X-Request-ID")).toBe(traceId);
    expect(response.headers.get("Server-Timing")).toMatch(/^app;dur=/);
    expect(traceEvents(info)).toEqual([
      expect.objectContaining({ event: "request.start", route: "courseChallenge" }),
      expect.objectContaining({ event: "request.complete", route: "courseChallenge" }),
    ]);
  });

  it("preserves one trace when an error rewrite re-enters the pipeline", async () => {
    const info = vi.spyOn(console, "info").mockImplementation(() => undefined);
    const locals: App.Locals = {};
    const rewrite: APIContext["rewrite"] = async (destination) => {
      requestPipelineState({ locals }).supabaseResponseHeaders.set("Pragma", "no-cache");
      const rewrittenUrl =
        destination instanceof Request ? new URL(destination.url) : new URL(destination, origin);
      return run(
        createContext({
          path: rewrittenUrl.pathname,
          pattern: routes.status.pattern,
          params: { code: "404" },
          locals,
        }),
        vi.fn(async () => new Response("Not found", { status: 404 })),
      );
    };
    const response = await run(
      createContext({
        path: "/courses/invalid%20offering/",
        pattern: routes.course.pattern,
        params: { offering: "invalid offering" },
        locals,
        rewrite,
      }),
    );

    expect(response.status).toBe(404);
    expect(response.headers.get("X-Request-ID")).toBe(traceId);
    expect(response.headers.get("Pragma")).toBe("no-cache");
    expect(locals.routeContext).toEqual({ kind: "public" });
    expect(traceEvents(info)).toEqual([
      expect.objectContaining({ event: "request.start", route: "course" }),
      expect.objectContaining({ event: "request.complete", route: "course" }),
    ]);
  });
});
