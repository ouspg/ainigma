import type { APIContext, AstroCookies } from "astro";
import { afterEach, beforeEach, describe, expect, it, vi } from "vite-plus/test";

const dependencies = vi.hoisted(() => ({
  createServerSupabaseClient: vi.fn(),
  listCourseAccessRequests: vi.fn(),
  listCourseMemberships: vi.fn(),
  loadAssignmentProgress: vi.fn(),
  loadCourseCatalogForRequest: vi.fn(),
  loadStudentProfile: vi.fn(),
  submitAssignmentAnswer: vi.fn(),
}));

vi.mock("./lib/supabase/server", () => ({
  createServerSupabaseClient: dependencies.createServerSupabaseClient,
}));

// Generic Vite tests do not install Astro's virtual-module alias.
vi.mock("astro:middleware", async () => import("astro/virtual-modules/middleware.js"));

vi.mock("./lib/auth/course-access", async (importOriginal) => {
  const original = await importOriginal<typeof import("./lib/auth/course-access")>();
  return {
    ...original,
    listCourseAccessRequests: dependencies.listCourseAccessRequests,
    listCourseMemberships: dependencies.listCourseMemberships,
  };
});

vi.mock("./lib/auth/profile", () => ({
  loadStudentProfile: dependencies.loadStudentProfile,
}));

vi.mock("./lib/auth/public-course-catalog-cache", () => ({
  loadCourseCatalogForRequest: dependencies.loadCourseCatalogForRequest,
}));

vi.mock("./lib/progress/assignment-progress", async (importOriginal) => {
  const original = await importOriginal<typeof import("./lib/progress/assignment-progress")>();
  return {
    ...original,
    loadAssignmentProgress: dependencies.loadAssignmentProgress,
    submitAssignmentAnswer: dependencies.submitAssignmentAnswer,
  };
});

import { PRIVATE_NO_STORE_CACHE_CONTROL } from "./lib/http/response-cache";
import {
  parseCourseDefinitionKey,
  parseCourseDefinitionReleaseId,
  parseCourseOfferingKey,
} from "./lib/learning/identifiers";
import { routes, type AstroRoutePattern } from "./lib/routes";
import { onRequest } from "./middleware";
import { POST as requestCourseAccess } from "./pages/api/courses/[offering]/access-request";
import {
  GET as getChallenge,
  POST as submitChallenge,
} from "./pages/api/courses/[offering]/challenge";
import { GET as finishAuthentication } from "./pages/auth/callback";
import { POST as startAuthentication } from "./pages/auth/start";

const origin = "https://ainigma.test";
const traceId = "11111111111111111111111111111111";
const traceparent = `00-${traceId}-2222222222222222-01`;
const offeringKey = parseCourseOfferingKey("test-course-a-local");
const courseDefinitionKey = parseCourseDefinitionKey("test-course-a");
const courseDefinitionReleaseId = parseCourseDefinitionReleaseId(
  "60000000-0000-0000-0000-000000000001",
);
const profile = { displayName: "Ada Learner", firstName: "Ada" };
const offering = {
  offeringKey,
  courseDefinitionKey,
  courseDefinitionReleaseId,
  code: "IC00AAAA",
  enrollmentMode: "approval_required" as const,
  startsAt: null,
  endsAt: null,
  externalUrl: null,
};
const membership = { offeringKey, courseDefinitionKey, courseDefinitionReleaseId };
const assignmentProgress = {
  assignmentId: "90000000-0000-0000-0000-000000000001",
  assignmentKey: "investigation-flag",
  assignmentVersion: "v1",
  completedSteps: [],
  status: "in-progress" as const,
};

function createSupabaseDouble() {
  return {
    auth: {
      exchangeCodeForSession: vi.fn(),
      getClaims: vi.fn(),
      signInWithOAuth: vi.fn(),
      verifyOtp: vi.fn(),
    },
    rpc: vi.fn(),
  };
}

let supabase = createSupabaseDouble();

interface ContextHarness {
  context: APIContext;
  rewrites: string[];
}

function createContext(
  path: string,
  init: RequestInit = {},
  params: Record<string, string | undefined> = {},
): ContextHarness {
  const url = new URL(path, origin);
  const headers = new Headers(init.headers);
  headers.set("traceparent", traceparent);
  const request = new Request(url, { ...init, headers });
  const rewrites: string[] = [];

  const context = {
    cookies: {} as AstroCookies,
    currentLocale: "en",
    isPrerendered: false,
    locals: {},
    params,
    redirect(location: string, status = 302) {
      return new Response(null, { status, headers: { Location: location } });
    },
    request,
    routePattern: routes.notFound.pattern,
    async rewrite(destination: string | URL | Request) {
      const rewrittenUrl =
        destination instanceof Request
          ? new URL(destination.url)
          : new URL(destination.toString(), url);
      rewrites.push(rewrittenUrl.pathname);
      const status = Number(rewrittenUrl.pathname.match(/\/status\/(\d+)\/?$/)?.[1] ?? 200);
      return new Response(`status ${status}`, { status });
    },
    url,
  } as APIContext;

  return { context, rewrites };
}

async function renderPage(
  path: string,
  routePattern: AstroRoutePattern,
  params: Record<string, string | undefined> = {},
  renderedStatus = 200,
) {
  const harness = createContext(path, {}, params);
  Object.assign(harness.context, { routePattern });
  const response = await onRequest(
    harness.context,
    async () => new Response("rendered", { status: renderedStatus }),
  );
  if (!response) throw new Error("The request pipeline returned no response");
  return { ...harness, response };
}

function expectPrivate(response: Response) {
  expect(response.headers.get("Cache-Control")).toBe(PRIVATE_NO_STORE_CACHE_CONTROL);
}

function endpointContext(
  path: string,
  init: RequestInit,
  params: Record<string, string | undefined> = {},
) {
  return createContext(path, init, params).context;
}

function authenticate(userId = "user-1") {
  supabase.auth.getClaims.mockResolvedValue({
    data: { claims: { sub: userId } },
    error: null,
  });
}

beforeEach(() => {
  vi.clearAllMocks();
  vi.spyOn(console, "info").mockImplementation(() => undefined);
  supabase = createSupabaseDouble();
  supabase.auth.getClaims.mockResolvedValue({ data: { claims: null }, error: null });
  supabase.auth.exchangeCodeForSession.mockResolvedValue({ error: null });
  supabase.auth.signInWithOAuth.mockResolvedValue({
    data: { url: "https://github.com/login/oauth/authorize" },
    error: null,
  });
  supabase.auth.verifyOtp.mockResolvedValue({ error: null });
  supabase.rpc.mockResolvedValue({ data: null, error: null });
  dependencies.createServerSupabaseClient.mockReturnValue(supabase);
  dependencies.listCourseAccessRequests.mockResolvedValue([]);
  dependencies.listCourseMemberships.mockResolvedValue([membership]);
  dependencies.loadAssignmentProgress.mockResolvedValue(assignmentProgress);
  dependencies.loadCourseCatalogForRequest.mockResolvedValue([offering]);
  dependencies.loadStudentProfile.mockResolvedValue(profile);
  dependencies.submitAssignmentAnswer.mockResolvedValue({ verdict: "correct" });
});

afterEach(() => {
  vi.restoreAllMocks();
});

describe("page behavior baseline", () => {
  it("renders anonymous home with only the public catalog", async () => {
    const { context, response } = await renderPage("/", routes.home.pattern);

    expect(response.status).toBe(200);
    expectPrivate(response);
    expect(context.locals).toMatchObject({
      traceId,
      availableCourseOfferings: [offering],
    });
    expect(context.locals.userId).toBeUndefined();
    expect(context.locals.profile).toBeUndefined();
    expect(supabase.auth.getClaims).toHaveBeenCalledOnce();
    expect(dependencies.loadCourseCatalogForRequest).toHaveBeenCalledOnce();
    expect(dependencies.loadStudentProfile).not.toHaveBeenCalled();
  });

  it("renders authenticated home with account data", async () => {
    authenticate();

    const { context, response } = await renderPage("/", routes.home.pattern);

    expect(response.status).toBe(200);
    expectPrivate(response);
    expect(context.locals).toMatchObject({
      userId: "user-1",
      profile,
      availableCourseOfferings: [offering],
    });
    expect(dependencies.loadStudentProfile).toHaveBeenCalledOnce();
  });

  it("renders login for guests and redirects authenticated viewers", async () => {
    const guest = await renderPage("/login/?next=%2Factivity%2F", routes.login.pattern);
    expect(guest.response.status).toBe(200);
    expectPrivate(guest.response);

    authenticate();
    const authenticated = await renderPage("/login/?next=%2Factivity%2F", routes.login.pattern);
    expect(authenticated.response.status).toBe(302);
    expect(authenticated.response.headers.get("Location")).toBe("/activity/");
    expectPrivate(authenticated.response);
    expect(authenticated.context.locals.userId).toBe("user-1");
  });

  it("redirects anonymous desk requests before loading account data", async () => {
    const { context, response } = await renderPage("/desk/", routes.desk.pattern);

    expect(response.status).toBe(302);
    expect(response.headers.get("Location")).toBe("/login/?next=%2Fdesk%2F");
    expectPrivate(response);
    expect(context.locals.profile).toBeUndefined();
    expect(dependencies.loadStudentProfile).not.toHaveBeenCalled();
    expect(dependencies.listCourseMemberships).not.toHaveBeenCalled();
  });

  it("renders authenticated desk with its complete account context", async () => {
    authenticate();

    const { context, response } = await renderPage("/desk/", routes.desk.pattern);

    expect(response.status).toBe(200);
    expectPrivate(response);
    expect(context.locals).toMatchObject({
      userId: "user-1",
      profile,
      courseMemberships: [membership],
      availableCourseOfferings: [offering],
    });
    expect(dependencies.loadStudentProfile).toHaveBeenCalledOnce();
    expect(dependencies.listCourseMemberships).toHaveBeenCalledOnce();
    expect(dependencies.loadCourseCatalogForRequest).toHaveBeenCalledOnce();
  });

  it("renders public course content without learner data for guests", async () => {
    const { context, response } = await renderPage(
      `/courses/${offeringKey}/`,
      routes.course.pattern,
      { offering: offeringKey },
    );

    expect(response.status).toBe(200);
    expectPrivate(response);
    expect(context.locals).toMatchObject({
      availableCourseOffering: offering,
      availableCourseOfferings: [offering],
      courseAccessState: "anonymous",
    });
    expect(context.locals.profile).toBeUndefined();
    expect(dependencies.listCourseMemberships).not.toHaveBeenCalled();
  });

  it("renders enrolled course content with an accepted learner context", async () => {
    authenticate();

    const { context, response } = await renderPage(
      `/courses/${offeringKey}/`,
      routes.course.pattern,
      { offering: offeringKey },
    );

    expect(response.status).toBe(200);
    expectPrivate(response);
    expect(context.locals).toMatchObject({
      userId: "user-1",
      profile,
      availableCourseOffering: offering,
      courseMemberships: [membership],
      courseAccessState: "accepted",
    });
    expect(dependencies.listCourseAccessRequests).toHaveBeenCalledOnce();
  });

  it("rewrites Supabase failures to a private 503 response", async () => {
    const logged = vi.spyOn(console, "error").mockImplementation(() => undefined);
    dependencies.loadCourseCatalogForRequest.mockRejectedValue(new Error("database unavailable"));

    const { response, rewrites } = await renderPage("/", routes.home.pattern);

    expect(response.status).toBe(503);
    expectPrivate(response);
    expect(rewrites).toEqual(["/status/503/"]);
    expect(logged).toHaveBeenCalledWith(
      "[ainigma supabase]",
      expect.objectContaining({
        event: "supabase.rpc.list_available_courses.public_home.error",
        trace_id: traceId,
      }),
    );
  });

  it("passes unmatched 404 responses through without contacting Supabase", async () => {
    const { response, rewrites } = await renderPage(
      "/not-a-route/",
      routes.notFound.pattern,
      {},
      404,
    );

    expect(response.status).toBe(404);
    expect(response.headers.get("Cache-Control")).toBeNull();
    expect(rewrites).toEqual([]);
    expect(dependencies.createServerSupabaseClient).not.toHaveBeenCalled();
  });
});

describe("endpoint behavior baseline", () => {
  it("rejects cross-origin mutations before contacting Supabase", async () => {
    const crossOrigin = { Origin: "https://attacker.example" };
    const accessResponse = await requestCourseAccess(
      endpointContext(
        `/api/courses/${offeringKey}/access-request`,
        { method: "POST", headers: crossOrigin },
        { offering: offeringKey },
      ),
    );
    const challengeResponse = await submitChallenge(
      endpointContext(
        `/api/courses/${offeringKey}/challenge`,
        {
          method: "POST",
          headers: { ...crossOrigin, "Content-Type": "application/json" },
          body: JSON.stringify({
            type: "flag",
            taskId: "investigation-flag",
            value: "answer",
            idempotencyKey: "request-1234",
          }),
        },
        { offering: offeringKey },
      ),
    );
    const authResponse = await startAuthentication(
      endpointContext("/auth/start", {
        method: "POST",
        headers: crossOrigin,
        body: new URLSearchParams({ next: "/desk/" }),
      }),
    );

    for (const response of [accessResponse, challengeResponse, authResponse]) {
      expect(response.status).toBe(403);
      expectPrivate(response);
    }
    expect(dependencies.createServerSupabaseClient).not.toHaveBeenCalled();
  });

  it("creates an authenticated course access request and returns to a local referrer", async () => {
    authenticate();
    const context = endpointContext(
      `/api/courses/${offeringKey}/access-request`,
      {
        method: "POST",
        headers: {
          Origin: origin,
          Referer: `${origin}/courses/${offeringKey}/?requested=true`,
        },
      },
      { offering: offeringKey },
    );

    const response = await requestCourseAccess(context);

    expect(response.status).toBe(303);
    expect(response.headers.get("Location")).toBe(`/courses/${offeringKey}/?requested=true`);
    expectPrivate(response);
    expect(supabase.rpc).toHaveBeenCalledWith("request_course_access", {
      p_offering_key: offeringKey,
    });
  });

  it("requires authentication before creating a course access request", async () => {
    const response = await requestCourseAccess(
      endpointContext(
        `/api/courses/${offeringKey}/access-request`,
        { method: "POST", headers: { Origin: origin } },
        { offering: offeringKey },
      ),
    );

    expect(response.status).toBe(401);
    expectPrivate(response);
    expect(supabase.rpc).not.toHaveBeenCalled();
  });

  it("loads challenge progress only after authentication and membership", async () => {
    authenticate();
    const response = await getChallenge(
      endpointContext(
        `/api/courses/${offeringKey}/challenge?taskId=investigation-flag`,
        { method: "GET" },
        { offering: offeringKey },
      ),
    );

    expect(response.status).toBe(200);
    expectPrivate(response);
    await expect(response.json()).resolves.toEqual({ progress: assignmentProgress });
    expect(dependencies.listCourseMemberships).toHaveBeenCalledOnce();
    expect(dependencies.loadAssignmentProgress).toHaveBeenCalledWith(
      supabase,
      offeringKey,
      "investigation-flag",
    );
  });

  it("requires course membership before loading challenge progress", async () => {
    authenticate();
    dependencies.listCourseMemberships.mockResolvedValue([]);

    const response = await getChallenge(
      endpointContext(
        `/api/courses/${offeringKey}/challenge?taskId=investigation-flag`,
        { method: "GET" },
        { offering: offeringKey },
      ),
    );

    expect(response.status).toBe(403);
    expectPrivate(response);
    expect(dependencies.loadAssignmentProgress).not.toHaveBeenCalled();
  });

  it("submits a challenge answer and returns refreshed progress", async () => {
    authenticate();
    const response = await submitChallenge(
      endpointContext(
        `/api/courses/${offeringKey}/challenge`,
        {
          method: "POST",
          headers: { Origin: origin, "Content-Type": "application/json" },
          body: JSON.stringify({
            type: "flag",
            taskId: "investigation-flag",
            value: "evidence",
            idempotencyKey: "request-1234",
          }),
        },
        { offering: offeringKey },
      ),
    );

    expect(response.status).toBe(200);
    expectPrivate(response);
    await expect(response.json()).resolves.toMatchObject({
      isCorrect: true,
      message: "Correct. The investigation checkpoint is complete.",
      progress: assignmentProgress,
    });
    expect(dependencies.submitAssignmentAnswer).toHaveBeenCalledWith(supabase, {
      assignmentId: assignmentProgress.assignmentId,
      answer: "evidence",
      idempotencyKey: "request-1234",
      subpartKey: null,
    });
    expect(dependencies.loadAssignmentProgress).toHaveBeenCalledTimes(2);
  });

  it("starts OAuth with a same-origin callback and a safe next path", async () => {
    const response = await startAuthentication(
      endpointContext("/auth/start", {
        method: "POST",
        headers: { Origin: origin },
        body: new URLSearchParams({ next: "/activity/?view=recent" }),
      }),
    );

    expect(response.status).toBe(303);
    expect(response.headers.get("Location")).toBe("https://github.com/login/oauth/authorize");
    expectPrivate(response);
    expect(supabase.auth.signInWithOAuth).toHaveBeenCalledWith({
      provider: "github",
      options: {
        redirectTo: `${origin}/auth/callback?next=%2Factivity%2F%3Fview%3Drecent`,
      },
    });
  });

  it("exchanges an auth callback code and redirects to the safe destination", async () => {
    const response = await finishAuthentication(
      endpointContext("/auth/callback?code=oauth-code&next=%2Fdesk%2F", { method: "GET" }),
    );

    expect(response.status).toBe(302);
    expect(response.headers.get("Location")).toBe("/desk/");
    expectPrivate(response);
    expect(supabase.auth.exchangeCodeForSession).toHaveBeenCalledWith("oauth-code");
  });
});
