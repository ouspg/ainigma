import type { APIContext, AstroCookies } from "astro";
import { beforeEach, describe, expect, it, vi } from "vite-plus/test";

const dependencies = vi.hoisted(() => ({
  getServerSupabaseClient: vi.fn(),
  loadCourseMembership: vi.fn(),
  getClaims: vi.fn(),
  signOut: vi.fn(),
}));

vi.mock("./lib/supabase/server", () => ({
  getServerSupabaseClient: dependencies.getServerSupabaseClient,
}));
vi.mock("./lib/learning/course-access", async (importOriginal) => ({
  ...(await importOriginal<typeof import("./lib/learning/course-access")>()),
  loadCourseMembership: dependencies.loadCourseMembership,
}));

// Generic Vite tests do not install Astro's virtual-module alias.
vi.mock("astro:middleware", async () => import("astro/virtual-modules/middleware.js"));

import { PRIVATE_NO_STORE_CACHE_CONTROL } from "./lib/http/response-cache";
import { initializeRequestPipeline, requestPipelineState } from "./lib/middleware/request-state";
import { requireEndpointRequest } from "./lib/http/endpoint";
import { resolveAppRoute, routes } from "./lib/routes";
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
  const requestHeaders = new Headers(headers);
  requestHeaders.set("traceparent", traceparent);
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
      headers: requestHeaders,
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
  dependencies.loadCourseMembership.mockResolvedValue(null);
  dependencies.getServerSupabaseClient.mockReturnValue({
    auth: { getClaims: dependencies.getClaims, signOut: dependencies.signOut },
  });
});

describe("ordered request middleware", () => {
  it("blocks an unguarded private handler, including HEAD requests", async () => {
    vi.spyOn(console, "info").mockImplementation(() => undefined);
    const next = vi.fn(async () => new Response("unguarded handler"));
    const response = await run(
      createContext({
        path: "/api/activity",
        pattern: routes.activityFeed.pattern,
        method: "HEAD",
      }),
      next,
    );
    expect(response.status).toBe(401);
    expect(next).not.toHaveBeenCalled();
    expect(dependencies.getClaims).toHaveBeenCalledOnce();
  });

  it("supplies verified identity and narrow membership before a course handler runs", async () => {
    vi.spyOn(console, "info").mockImplementation(() => undefined);
    dependencies.getClaims.mockResolvedValue({ data: { claims: { sub: "user-1" } }, error: null });
    const membership = {
      courseDefinitionKey: "security-fundamentals",
      offeringKey: "spring-2026",
      courseDefinitionReleaseId: null,
    };
    dependencies.loadCourseMembership.mockResolvedValue(membership);
    const context = createContext({
      path: `/api/courses/${offeringKey}/assignment-workspace`,
      pattern: routes.courseAssignmentWorkspace.pattern,
      params: { offering: offeringKey },
    });
    const response = await run(
      context,
      vi.fn(async () => {
        const endpoint = requireEndpointRequest(context, "courseAssignmentWorkspace");
        expect(endpoint.userId).toBe("user-1");
        expect(endpoint.params.courseRouteKey).toBe(offeringKey);
        expect(endpoint.membership).toBe(membership);
        return new Response("authorized");
      }),
    );
    expect(response.status).toBe(200);
    expect(dependencies.getClaims).toHaveBeenCalledOnce();
    expect(dependencies.loadCourseMembership).toHaveBeenCalledOnce();
  });

  it("allows authenticated access requests before membership exists", async () => {
    vi.spyOn(console, "info").mockImplementation(() => undefined);
    dependencies.getClaims.mockResolvedValue({ data: { claims: { sub: "user-1" } }, error: null });
    const response = await run(
      createContext({
        path: `/api/courses/${offeringKey}/access-request`,
        pattern: routes.courseAccessRequest.pattern,
        params: { offering: offeringKey },
        method: "POST",
        headers: { Origin: origin },
      }),
    );
    expect(response.status).toBe(200);
    expect(dependencies.loadCourseMembership).not.toHaveBeenCalled();
  });

  it("rejects inactive membership without entering an unguarded handler", async () => {
    vi.spyOn(console, "info").mockImplementation(() => undefined);
    dependencies.getClaims.mockResolvedValue({ data: { claims: { sub: "user-1" } }, error: null });
    const next = vi.fn(async () => new Response("unguarded handler"));
    const response = await run(
      createContext({
        path: `/api/courses/${offeringKey}/assignment-workspace`,
        pattern: routes.courseAssignmentWorkspace.pattern,
        params: { offering: offeringKey },
      }),
      next,
    );
    expect(response.status).toBe(403);
    expect(next).not.toHaveBeenCalled();
  });

  it("rejects invalid endpoint parameters before authentication or handler work", async () => {
    vi.spyOn(console, "info").mockImplementation(() => undefined);
    const next = vi.fn(async () => new Response("unguarded handler"));
    const response = await run(
      createContext({
        path: "/api/courses/invalid%20key/assignment-workspace",
        pattern: routes.courseAssignmentWorkspace.pattern,
        params: { offering: "invalid key" },
      }),
      next,
    );
    expect(response.status).toBe(404);
    expect(next).not.toHaveBeenCalled();
    expect(dependencies.getServerSupabaseClient).not.toHaveBeenCalled();
  });

  it("fails closed when a handler is called without enforced context", () => {
    const context = createContext({ path: "/api/activity", pattern: routes.activityFeed.pattern });
    initializeRequestPipeline(
      context,
      resolveAppRoute(context.routePattern, context.params, "GET"),
    );
    expect(() => requireEndpointRequest(context, "activityFeed")).toThrow(
      "enforced endpoint context",
    );
  });

  it("preserves safe public asset failures when routing rejects missing parameters", async () => {
    vi.spyOn(console, "info").mockImplementation(() => undefined);
    const next = vi.fn(async () => new Response("unexpected"));
    const response = await run(
      createContext({ path: "/course-assets/", pattern: routes.courseAsset.pattern }),
      next,
    );
    expect(response.status).toBe(404);
    expect(response.headers.get("Content-Security-Policy")).toBe("default-src 'none'; sandbox");
    expect(response.headers.get("X-Content-Type-Options")).toBe("nosniff");
    expect(await response.text()).toBe("Not Found");
    expect(next).not.toHaveBeenCalled();
    expect(dependencies.getServerSupabaseClient).not.toHaveBeenCalled();
  });

  it("leaves public caching unchanged and applies private endpoint caching", async () => {
    vi.spyOn(console, "info").mockImplementation(() => undefined);
    const publicContext = createContext({ path: "/about/", pattern: routes.about.pattern });
    const publicResponse = await run(publicContext);
    const endpointResponse = await run(
      createContext({
        path: `/api/courses/${offeringKey}/assignment-workspace`,
        pattern: routes.courseAssignmentWorkspace.pattern,
        params: { offering: offeringKey },
      }),
    );

    expect(publicResponse.headers.get("Cache-Control")).toBeNull();
    expect(publicContext.locals.routeContext).toEqual({ kind: "public" });
    expect(endpointResponse.headers.get("Cache-Control")).toBe(PRIVATE_NO_STORE_CACHE_CONTROL);
    expect(endpointResponse.status).toBe(401);
    expect(dependencies.getServerSupabaseClient).toHaveBeenCalledOnce();
  });

  it("loads one request-scoped viewer before enforcing participant access", async () => {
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
    expect(dependencies.getClaims).toHaveBeenCalledOnce();
    expect(dependencies.signOut).toHaveBeenCalledWith({ scope: "local" });
    expect(next).not.toHaveBeenCalled();
  });

  it("assumes anonymous when no Supabase auth cookie is present", async () => {
    vi.spyOn(console, "info").mockImplementation(() => undefined);
    const response = await run(createContext({ path: "/desk/", pattern: routes.desk.pattern }));

    expect(response.status).toBe(302);
    expect(response.headers.get("Location")).toBe("/login/?next=%2Fdesk%2F");
    expect(dependencies.getServerSupabaseClient).toHaveBeenCalledOnce();
    expect(dependencies.getClaims).not.toHaveBeenCalled();
  });

  it("merges Supabase refresh headers into an authenticated page response", async () => {
    vi.spyOn(console, "info").mockImplementation(() => undefined);
    dependencies.getServerSupabaseClient.mockImplementation((context: APIContext) => ({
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
        path: `/api/courses/${offeringKey}/assignment-workspace`,
        pattern: routes.courseAssignmentWorkspace.pattern,
        params: { offering: offeringKey },
        method: "DELETE",
      }),
      next,
    );

    expect(response.status).toBe(405);
    expect(response.headers.get("Allow")).toBe("GET, HEAD, POST");
    expect(response.headers.get("Cache-Control")).toBe(PRIVATE_NO_STORE_CACHE_CONTROL);
    expect(next).not.toHaveBeenCalled();
    expect(dependencies.getServerSupabaseClient).not.toHaveBeenCalled();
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
    expect(dependencies.getServerSupabaseClient).not.toHaveBeenCalled();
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
      "[ainigma]",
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
        path: `/api/courses/${offeringKey}/assignment-workspace`,
        pattern: routes.courseAssignmentWorkspace.pattern,
        params: { offering: offeringKey },
      }),
    );

    expect(response.headers.get("X-Request-ID")).toBe(traceId);
    expect(response.headers.get("Server-Timing")).toMatch(/^app;dur=/);
    expect(traceEvents(info)).toEqual([
      expect.objectContaining({ event: "request.start", route: "courseAssignmentWorkspace" }),
      expect.objectContaining({ event: "request.complete", route: "courseAssignmentWorkspace" }),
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

  it("renders an existing not-found rewrite once and retains refreshed response headers", async () => {
    const info = vi.spyOn(console, "info").mockImplementation(() => undefined);
    const locals: App.Locals = {};
    dependencies.getClaims.mockResolvedValue({ data: { claims: { sub: "user-1" } }, error: null });
    dependencies.getServerSupabaseClient.mockImplementation((context: APIContext) => {
      requestPipelineState(context).supabaseResponseHeaders.set("Pragma", "no-cache");
      return {
        auth: { getClaims: dependencies.getClaims },
        rpc: vi.fn(async () => ({ data: [], error: null })),
      };
    });
    const render = vi.fn(async () => new Response("Not found", { status: 404 }));
    const rewrite = vi.fn<APIContext["rewrite"]>(async () =>
      run(
        createContext({
          path: "/status/404/",
          pattern: routes.status.pattern,
          params: { code: "404" },
          locals,
        }),
        render,
      ),
    );
    const response = await run(
      createContext({
        path: `/courses/${offeringKey}/`,
        pattern: routes.course.pattern,
        params: { offering: offeringKey },
        headers: { Cookie: "sb-project-ref-auth-token=present" },
        locals,
        rewrite,
      }),
    );
    expect(response.status).toBe(404);
    expect(rewrite).toHaveBeenCalledOnce();
    expect(render).toHaveBeenCalledOnce();
    expect(dependencies.getClaims).toHaveBeenCalledOnce();
    expect(response.headers.get("Pragma")).toBe("no-cache");
    expect(response.headers.get("Cache-Control")).toBe(PRIVATE_NO_STORE_CACHE_CONTROL);
    expect(response.headers.get("X-Request-ID")).toBe(traceId);
    expect(traceEvents(info)).toEqual([
      expect.objectContaining({ event: "request.start", route: "course" }),
      expect.objectContaining({ event: "request.complete", route: "course" }),
    ]);
  });
});
