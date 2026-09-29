import type { APIContext, APIRoute, AstroCookies } from "astro";
import { AuthApiError } from "@supabase/supabase-js";
import { afterEach, beforeEach, describe, expect, it, vi } from "vite-plus/test";

const dependencies = vi.hoisted(() => ({
  createSignedUrl: vi.fn(),
  createServerSupabaseClient: vi.fn(),
  listCourseAccessRequests: vi.fn(),
  listCourseMemberships: vi.fn(),
  loadAssignmentProgress: vi.fn(),
  loadAssignmentWorkspaceStatus: vi.fn(),
  loadChallengeConnectionStatus: vi.fn(),
  loadCourseCatalogForRequest: vi.fn(),
  loadLearningSnapshot: vi.fn(),
  loadStudentProfile: vi.fn(),
  requestAssignmentWorkspace: vi.fn(),
  resolveAssignmentDownload: vi.fn(),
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

vi.mock("./lib/assignment-workspace/repository", async (importOriginal) => {
  const original = await importOriginal<typeof import("./lib/assignment-workspace/repository")>();
  return {
    ...original,
    loadAssignmentWorkspaceStatus: dependencies.loadAssignmentWorkspaceStatus,
    loadChallengeConnectionStatus: dependencies.loadChallengeConnectionStatus,
    requestAssignmentWorkspace: dependencies.requestAssignmentWorkspace,
    resolveAssignmentDownload: dependencies.resolveAssignmentDownload,
  };
});

vi.mock("./lib/auth/public-course-catalog-cache", async (importOriginal) => {
  const original = await importOriginal<typeof import("./lib/auth/public-course-catalog-cache")>();
  return {
    ...original,
    loadCourseCatalogForRequest: dependencies.loadCourseCatalogForRequest,
  };
});

vi.mock("./lib/learning/repository", async (importOriginal) => {
  const original = await importOriginal<typeof import("./lib/learning/repository")>();
  return {
    ...original,
    loadLearningSnapshot: dependencies.loadLearningSnapshot,
  };
});

vi.mock("./lib/progress/assignment-progress", async (importOriginal) => {
  const original = await importOriginal<typeof import("./lib/progress/assignment-progress")>();
  return {
    ...original,
    loadAssignmentProgress: dependencies.loadAssignmentProgress,
    submitAssignmentAnswer: dependencies.submitAssignmentAnswer,
  };
});

import { PRIVATE_NO_STORE_CACHE_CONTROL } from "./lib/http/response-cache";
import { AssignmentRpcError } from "./lib/progress/assignment-progress";
import { requestPipelineState } from "./lib/middleware/request-state";
import {
  buildCourseRouteKey,
  parseCourseDefinitionKey,
  parseCourseDefinitionReleaseId,
  parseCourseOfferingKey,
} from "./lib/learning/identifiers";
import type { LearningSnapshot } from "./lib/learning/repository";
import { routes, type AstroRoutePattern } from "./lib/routes";
import { onRequest } from "./middleware";
import { POST as requestCourseAccess } from "./pages/api/courses/[offering]/access-request";
import { POST as requestCourseRepository } from "./pages/api/courses/[offering]/repository";
import {
  GET as getChallenge,
  POST as submitChallenge,
} from "./pages/api/courses/[offering]/challenge";
import { GET as getAssignmentDownload } from "./pages/api/courses/[offering]/assignment-downloads/[output]";
import {
  GET as getAssignmentWorkspace,
  POST as mutateAssignmentWorkspace,
} from "./pages/api/courses/[offering]/assignment-workspace";
import { GET as finishAuthentication } from "./pages/auth/callback";
import { POST as signOut } from "./pages/auth/sign-out";
import { POST as startAuthentication } from "./pages/auth/start";

const origin = "https://ainigma.test";
const traceId = "11111111111111111111111111111111";
const traceparent = `00-${traceId}-2222222222222222-01`;
const authenticatedRequestInit = {
  headers: { Cookie: "sb-project-ref-auth-token=present" },
} satisfies RequestInit;
const offeringKey = parseCourseOfferingKey("test-course-a-local");
const courseDefinitionKey = parseCourseDefinitionKey("test-course-a");
const courseRouteKey = buildCourseRouteKey(courseDefinitionKey, offeringKey);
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
const membership = {
  offeringKey,
  courseDefinitionKey,
  courseDefinitionReleaseId,
};
const learning = {
  asOf: "2026-09-18T12:00:00+00:00",
  courseOfferings: [
    {
      offeringKey,
      courseDefinitionKey,
      courseDefinitionReleaseId,
      startDate: "2026-08-24T00:00:00+00:00",
      endDate: "2026-12-13T00:00:00+00:00",
      progress: 0,
      status: "not-started",
      earnedPoints: 0,
      availablePoints: 6,
      completedActivities: 0,
      totalActivities: 1,
    },
  ],
  assignments: [],
  announcements: [],
  activity: [],
} satisfies LearningSnapshot;
const assignmentProgress = {
  assignmentId: "90000000-0000-0000-0000-000000000001",
  assignmentKey: "investigation-flag",
  assignmentVersion: "v1",
  completedSteps: [],
  answerSubparts: ["answer"],
  effectiveDeadline: null,
  generationLocked: false,
  status: "in-progress" as const,
};

function createSupabaseDouble() {
  return {
    auth: {
      exchangeCodeForSession: vi.fn(),
      getClaims: vi.fn(),
      signInWithOAuth: vi.fn(),
      signOut: vi.fn(),
      verifyOtp: vi.fn(),
    },
    rpc: vi.fn(),
    storage: {
      from: vi.fn(() => ({ createSignedUrl: dependencies.createSignedUrl })),
    },
  };
}

let supabase = createSupabaseDouble();
let supabaseContext: APIContext | undefined;

function emitSupabaseCacheHeaders(): void {
  if (!supabaseContext) throw new Error("Supabase was used without a request context");
  const headers = requestPipelineState(supabaseContext).supabaseResponseHeaders;
  headers.set("Cache-Control", "private, no-cache, no-store, must-revalidate, max-age=0");
  headers.set("Expires", "0");
  headers.set("Pragma", "no-cache");
}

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
  init: RequestInit = {},
) {
  const harness = createContext(path, init, params);
  Object.assign(harness.context, { routePattern });
  const response = await onRequest(
    harness.context,
    async () => new Response("rendered", { status: renderedStatus }),
  );
  if (!response) throw new Error("The request pipeline returned no response");
  return { ...harness, response };
}

function renderAuthenticatedPage(
  path: string,
  routePattern: AstroRoutePattern,
  params: Record<string, string | undefined> = {},
) {
  return renderPage(path, routePattern, params, 200, authenticatedRequestInit);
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

async function runEndpoint(
  handler: APIRoute,
  routePattern: AstroRoutePattern,
  context: APIContext,
): Promise<Response> {
  Object.assign(context, { routePattern });
  const response = await onRequest(context, async () => {
    const endpointResponse = await handler(context);
    if (!endpointResponse) throw new Error("The endpoint returned no response");
    return endpointResponse;
  });
  if (!response) throw new Error("The request pipeline returned no response");
  return response;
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
  supabaseContext = undefined;
  supabase = createSupabaseDouble();
  supabase.auth.getClaims.mockResolvedValue({
    data: { claims: null },
    error: null,
  });
  supabase.auth.exchangeCodeForSession.mockResolvedValue({ error: null });
  supabase.auth.signInWithOAuth.mockResolvedValue({
    data: { url: "https://github.com/login/oauth/authorize" },
    error: null,
  });
  supabase.auth.signOut.mockResolvedValue({ error: null });
  supabase.auth.verifyOtp.mockResolvedValue({ error: null });
  supabase.rpc.mockResolvedValue({ data: null, error: null });
  dependencies.createServerSupabaseClient.mockImplementation((context: APIContext) => {
    supabaseContext = context;
    return supabase;
  });
  dependencies.listCourseAccessRequests.mockResolvedValue([]);
  dependencies.listCourseMemberships.mockResolvedValue([membership]);
  dependencies.loadAssignmentProgress.mockResolvedValue(assignmentProgress);
  dependencies.loadAssignmentWorkspaceStatus.mockResolvedValue({
    assignmentId: assignmentProgress.assignmentId,
    assignmentKey: assignmentProgress.assignmentKey,
    assignmentVersion: assignmentProgress.assignmentVersion,
    hasInstance: true,
    state: "stopped",
    generationId: "90000000-0000-4000-8000-000000000004",
    instanceId: "90000000-0000-4000-8000-000000000005",
    requestedAt: "2026-09-18T10:00:00Z",
    failureCode: null,
    supportReference: null,
  });
  dependencies.loadChallengeConnectionStatus.mockResolvedValue(null);
  dependencies.loadCourseCatalogForRequest.mockResolvedValue([offering]);
  dependencies.loadLearningSnapshot.mockResolvedValue(learning);
  dependencies.loadStudentProfile.mockResolvedValue(profile);
  dependencies.resolveAssignmentDownload.mockResolvedValue({
    outputId: "90000000-0000-4000-8000-000000000002",
    outputKey: "starter",
    downloadName: "starter-files.zip",
    mediaType: "application/zip",
    objectRef: "90000000-0000-0000-0000-000000000003/starter/" + "a".repeat(64),
    digest: "a".repeat(64),
    sizeBytes: 4096,
  });
  dependencies.createSignedUrl.mockResolvedValue({
    data: {
      signedUrl: `${origin}/storage/v1/object/sign/assignment-downloads/signed`,
    },
    error: null,
  });
  dependencies.submitAssignmentAnswer.mockResolvedValue({
    assignmentId: assignmentProgress.assignmentId,
    subpartKey: "answer",
    generationId: "90000000-0000-4000-8000-000000000004",
    verdict: "correct",
  });
});

afterEach(() => {
  vi.restoreAllMocks();
  vi.unstubAllEnvs();
});

describe("page behavior baseline", () => {
  it("renders anonymous home with only the public catalog", async () => {
    const { context, response } = await renderPage("/", routes.home.pattern);

    expect(response.status).toBe(200);
    expectPrivate(response);
    expect(context.locals.routeContext).toEqual({
      kind: "home",
      viewer: { kind: "anonymous" },
      offerings: [offering],
    });
    expect(context.locals.traceId).toBe(traceId);
    expect(supabase.auth.getClaims).not.toHaveBeenCalled();
    expect(dependencies.loadCourseCatalogForRequest).toHaveBeenCalledOnce();
    expect(dependencies.loadStudentProfile).not.toHaveBeenCalled();
  });

  it("renders authenticated home with account data", async () => {
    authenticate();

    const { context, response } = await renderAuthenticatedPage("/", routes.home.pattern);

    expect(response.status).toBe(200);
    expectPrivate(response);
    expect(context.locals.routeContext).toEqual({
      kind: "home",
      viewer: { kind: "authenticated", userId: "user-1" },
      profile,
      offerings: [offering],
    });
    expect(dependencies.loadStudentProfile).toHaveBeenCalledOnce();
  });

  it("renders login for guests and redirects authenticated viewers", async () => {
    const guest = await renderPage("/login/?next=%2Factivity%2F", routes.login.pattern);
    expect(guest.response.status).toBe(200);
    expectPrivate(guest.response);
    expect(guest.context.locals.routeContext).toEqual({ kind: "public" });

    authenticate();
    const authenticated = await renderAuthenticatedPage(
      "/login/?next=%2Factivity%2F",
      routes.login.pattern,
    );
    expect(authenticated.response.status).toBe(302);
    expect(authenticated.response.headers.get("Location")).toBe("/activity/");
    expectPrivate(authenticated.response);
    expect(authenticated.context.locals.routeContext).toBeUndefined();
  });

  it("redirects anonymous desk requests before loading account data", async () => {
    const { context, response } = await renderPage("/desk/", routes.desk.pattern);

    expect(response.status).toBe(302);
    expect(response.headers.get("Location")).toBe("/login/?next=%2Fdesk%2F");
    expectPrivate(response);
    expect(context.locals.routeContext).toBeUndefined();
    expect(dependencies.loadStudentProfile).not.toHaveBeenCalled();
    expect(dependencies.listCourseMemberships).not.toHaveBeenCalled();
  });

  it("renders authenticated desk with its complete account context", async () => {
    authenticate();

    const { context, response } = await renderAuthenticatedPage("/desk/", routes.desk.pattern);

    expect(response.status).toBe(200);
    expectPrivate(response);
    expect(context.locals.routeContext).toEqual({
      kind: "learner",
      viewer: { kind: "authenticated", userId: "user-1" },
      profile,
      learning,
      offerings: [offering],
    });
    expect(dependencies.loadStudentProfile).toHaveBeenCalledOnce();
    expect(dependencies.listCourseMemberships).not.toHaveBeenCalled();
    expect(dependencies.loadCourseCatalogForRequest).toHaveBeenCalledOnce();
  });

  it("renders public course content without learner data for guests", async () => {
    const { context, response } = await renderPage(
      `/courses/${courseRouteKey}/`,
      routes.course.pattern,
      { offering: courseRouteKey },
    );

    expect(response.status).toBe(200);
    expectPrivate(response);
    expect(context.locals.routeContext).toEqual({
      kind: "course",
      viewer: { kind: "anonymous" },
      accessState: "anonymous",
      offering,
      offerings: [offering],
    });
    expect(dependencies.listCourseMemberships).not.toHaveBeenCalled();
  });

  it("renders enrolled course content with an accepted learner context", async () => {
    authenticate();

    const { context, response } = await renderAuthenticatedPage(
      `/courses/${courseRouteKey}/`,
      routes.course.pattern,
      { offering: courseRouteKey },
    );

    expect(response.status).toBe(200);
    expectPrivate(response);
    expect(context.locals.routeContext).toEqual({
      kind: "course",
      viewer: { kind: "authenticated", userId: "user-1" },
      accessState: "accepted",
      profile,
      learning,
      offering,
      offerings: [offering],
    });
    expect(dependencies.listCourseAccessRequests).toHaveBeenCalledOnce();
    expect(dependencies.listCourseMemberships).not.toHaveBeenCalled();
  });

  it("rewrites Supabase failures to a private 503 response", async () => {
    const logged = vi.spyOn(console, "error").mockImplementation(() => undefined);
    dependencies.loadCourseCatalogForRequest.mockRejectedValue(new Error("database unavailable"));

    const { context, response, rewrites } = await renderPage("/", routes.home.pattern);

    expect(response.status).toBe(503);
    expectPrivate(response);
    expect(rewrites).toEqual(["/status/503/"]);
    expect(context.locals.routeContext).toBeUndefined();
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
    const accessResponse = await runEndpoint(
      requestCourseAccess,
      routes.courseAccessRequest.pattern,
      endpointContext(
        `/api/courses/${courseRouteKey}/access-request`,
        { method: "POST", headers: crossOrigin },
        { offering: courseRouteKey },
      ),
    );
    const challengeResponse = await runEndpoint(
      submitChallenge,
      routes.courseChallenge.pattern,
      endpointContext(
        `/api/courses/${courseRouteKey}/challenge`,
        {
          method: "POST",
          headers: { ...crossOrigin, "Content-Type": "application/json" },
          body: JSON.stringify({
            type: "flag",
            assignmentKey: "investigation-flag",
            value: "answer",
            idempotencyKey: "request-1234",
          }),
        },
        { offering: courseRouteKey },
      ),
    );
    const workspaceResponse = await runEndpoint(
      mutateAssignmentWorkspace,
      routes.courseAssignmentWorkspace.pattern,
      endpointContext(
        `/api/courses/${courseRouteKey}/assignment-workspace`,
        {
          method: "POST",
          headers: { ...crossOrigin, "Content-Type": "application/json" },
          body: JSON.stringify({
            action: "submit_answer",
            assignmentKey: "investigation-flag",
            subpartKey: "answer",
            value: "answer",
            idempotencyKey: "answer-request-0001",
          }),
        },
        { offering: courseRouteKey },
      ),
    );
    const repositoryResponse = await runEndpoint(
      requestCourseRepository,
      routes.courseRepository.pattern,
      endpointContext(
        `/api/courses/${courseRouteKey}/repository`,
        { method: "POST", headers: crossOrigin },
        { offering: courseRouteKey },
      ),
    );
    const authResponse = await runEndpoint(
      startAuthentication,
      routes.authStart.pattern,
      endpointContext("/auth/start", {
        method: "POST",
        headers: crossOrigin,
        body: new URLSearchParams({ next: "/desk/" }),
      }),
    );
    const signOutResponse = await runEndpoint(
      signOut,
      routes.authSignOut.pattern,
      endpointContext("/auth/sign-out", {
        method: "POST",
        headers: { ...crossOrigin, "Content-Type": "application/json" },
        body: "{}",
      }),
    );

    for (const response of [
      accessResponse,
      repositoryResponse,
      challengeResponse,
      workspaceResponse,
      authResponse,
      signOutResponse,
    ]) {
      expect(response.status).toBe(403);
      expectPrivate(response);
    }
    expect(dependencies.createServerSupabaseClient).not.toHaveBeenCalled();
  });

  it("rejects a JSON mutation without the JSON media type", async () => {
    const response = await runEndpoint(
      submitChallenge,
      routes.courseChallenge.pattern,
      endpointContext(
        `/api/courses/${courseRouteKey}/challenge`,
        {
          method: "POST",
          headers: { Origin: origin, "Content-Type": "text/plain" },
          body: "{}",
        },
        { offering: courseRouteKey },
      ),
    );

    expect(response.status).toBe(415);
    expectPrivate(response);
    expect(response.headers.get("Content-Type")).toBe("application/json; charset=utf-8");
    await expect(response.json()).resolves.toEqual({
      error: "json_content_type_required",
    });
    expect(dependencies.createServerSupabaseClient).not.toHaveBeenCalled();
  });

  it("creates an authenticated course access request and returns to a local referrer", async () => {
    authenticate();
    supabase.rpc.mockImplementation(async (name: string) => ({
      data:
        name === "list_available_courses"
          ? [
              {
                offering_key: offeringKey,
                course_definition_key: courseDefinitionKey,
                course_definition_release_id: courseDefinitionReleaseId,
                code: offering.code,
                enrollment_mode: offering.enrollmentMode,
                starts_at: null,
                ends_at: null,
                external_url: null,
              },
            ]
          : null,
      error: null,
    }));
    const context = endpointContext(
      `/api/courses/${courseRouteKey}/access-request`,
      {
        method: "POST",
        headers: {
          Origin: origin,
          Referer: `${origin}/courses/${courseRouteKey}/?requested=true`,
        },
      },
      { offering: courseRouteKey },
    );

    const response = await runEndpoint(
      requestCourseAccess,
      routes.courseAccessRequest.pattern,
      context,
    );

    expect(response.status).toBe(303);
    expect(response.headers.get("Location")).toBe(`/courses/${courseRouteKey}/?requested=true`);
    expectPrivate(response);
    expect(supabase.rpc).toHaveBeenCalledWith("request_course_access", {
      p_course_route_key: courseRouteKey,
    });
  });

  it("requires authentication before creating a course access request", async () => {
    const response = await runEndpoint(
      requestCourseAccess,
      routes.courseAccessRequest.pattern,
      endpointContext(
        `/api/courses/${courseRouteKey}/access-request`,
        { method: "POST", headers: { Origin: origin } },
        { offering: courseRouteKey },
      ),
    );

    expect(response.status).toBe(401);
    expectPrivate(response);
    expect(supabase.rpc).not.toHaveBeenCalled();
  });

  it("queues an authenticated repository request and returns to a local referrer", async () => {
    authenticate();
    supabase.rpc.mockResolvedValue({
      data: {
        offering_key: offeringKey,
        state: "queued",
        requested_at: "2026-09-22T08:00:00+00:00",
        updated_at: "2026-09-22T08:00:00+00:00",
      },
      error: null,
    });
    const response = await runEndpoint(
      requestCourseRepository,
      routes.courseRepository.pattern,
      endpointContext(
        `/api/courses/${courseRouteKey}/repository`,
        {
          method: "POST",
          headers: {
            Origin: origin,
            Referer: `${origin}/courses/${courseRouteKey}/?repository=requested`,
          },
        },
        { offering: courseRouteKey },
      ),
    );

    expect(response.status).toBe(303);
    expect(response.headers.get("Location")).toBe(
      `/courses/${courseRouteKey}/?repository=requested`,
    );
    expectPrivate(response);
    expect(supabase.rpc).toHaveBeenCalledWith("request_my_course_repository", {
      p_course_route_key: courseRouteKey,
    });
  });

  it("loads challenge progress only after authentication and membership", async () => {
    authenticate();
    const response = await runEndpoint(
      getChallenge,
      routes.courseChallenge.pattern,
      endpointContext(
        `/api/courses/${courseRouteKey}/challenge?assignmentKey=investigation-flag`,
        { method: "GET" },
        { offering: courseRouteKey },
      ),
    );

    expect(response.status).toBe(200);
    expectPrivate(response);
    await expect(response.json()).resolves.toEqual({
      progress: assignmentProgress,
    });
    expect(dependencies.listCourseMemberships).toHaveBeenCalledOnce();
    expect(dependencies.loadAssignmentProgress).toHaveBeenCalledWith(
      supabase,
      courseRouteKey,
      "investigation-flag",
    );
  });

  it("requires course membership before loading challenge progress", async () => {
    authenticate();
    dependencies.listCourseMemberships.mockResolvedValue([]);

    const response = await runEndpoint(
      getChallenge,
      routes.courseChallenge.pattern,
      endpointContext(
        `/api/courses/${courseRouteKey}/challenge?assignmentKey=investigation-flag`,
        { method: "GET" },
        { offering: courseRouteKey },
      ),
    );

    expect(response.status).toBe(403);
    expectPrivate(response);
    expect(dependencies.loadAssignmentProgress).not.toHaveBeenCalled();
  });

  it("binds a private assignment download to the authorized route before signing it", async () => {
    vi.stubEnv("PUBLIC_SUPABASE_URL", "http://127.0.0.1:8000");
    vi.stubEnv("PUBLIC_SUPABASE_PUBLISHABLE_KEY", "publishable-test-key");
    vi.stubEnv("SUPABASE_INTERNAL_URL", "http://127.0.0.1:54321");
    dependencies.createSignedUrl.mockResolvedValue({
      data: {
        signedUrl:
          "http://127.0.0.1:54321/storage/v1/object/sign/assignment-downloads/signed?token=signed-token&download=starter-files.zip",
      },
      error: null,
    });
    authenticate();
    const outputId = "90000000-0000-4000-8000-000000000002";
    const response = await runEndpoint(
      getAssignmentDownload,
      routes.courseAssignmentDownload.pattern,
      endpointContext(
        `/api/courses/${courseRouteKey}/assignment-downloads/${outputId}?assignmentKey=investigation-flag`,
        { method: "GET" },
        { offering: courseRouteKey, output: outputId },
      ),
    );

    expect(response.status).toBe(303);
    expect(response.headers.get("Location")).toBe(
      "http://127.0.0.1:8000/storage/v1/object/sign/assignment-downloads/signed?token=signed-token&download=starter-files.zip",
    );
    expectPrivate(response);
    expect(dependencies.loadAssignmentProgress).toHaveBeenCalledWith(
      supabase,
      courseRouteKey,
      "investigation-flag",
    );
    expect(dependencies.resolveAssignmentDownload).toHaveBeenCalledWith(
      supabase,
      assignmentProgress.assignmentId,
      outputId,
    );
    expect(supabase.storage.from).toHaveBeenCalledWith("assignment-downloads");
    expect(dependencies.createSignedUrl).toHaveBeenCalledWith(
      `90000000-0000-0000-0000-000000000003/starter/${"a".repeat(64)}`,
      60,
      { download: "starter-files.zip" },
    );
  });

  it("removes the internal gateway port from a production assignment download URL", async () => {
    vi.stubEnv("PUBLIC_SUPABASE_URL", "https://api.example.test");
    vi.stubEnv("PUBLIC_SUPABASE_PUBLISHABLE_KEY", "publishable-test-key");
    vi.stubEnv("SUPABASE_INTERNAL_URL", "http://127.0.0.1:54321");
    dependencies.createSignedUrl.mockResolvedValue({
      data: {
        signedUrl:
          "http://127.0.0.1:54321/storage/v1/object/sign/assignment-downloads/signed?token=signed-token",
      },
      error: null,
    });
    authenticate();
    const outputId = "90000000-0000-4000-8000-000000000002";
    const response = await runEndpoint(
      getAssignmentDownload,
      routes.courseAssignmentDownload.pattern,
      endpointContext(
        `/api/courses/${courseRouteKey}/assignment-downloads/${outputId}?assignmentKey=investigation-flag`,
        { method: "GET" },
        { offering: courseRouteKey, output: outputId },
      ),
    );

    expect(response.status).toBe(303);
    expect(response.headers.get("Location")).toBe(
      "https://api.example.test/storage/v1/object/sign/assignment-downloads/signed?token=signed-token",
    );
    expectPrivate(response);
  });

  it("rejects a signed assignment download URL from another origin", async () => {
    vi.stubEnv("PUBLIC_SUPABASE_URL", "http://127.0.0.1:8000");
    vi.stubEnv("PUBLIC_SUPABASE_PUBLISHABLE_KEY", "publishable-test-key");
    vi.stubEnv("SUPABASE_INTERNAL_URL", "http://127.0.0.1:54321");
    dependencies.createSignedUrl.mockResolvedValue({
      data: {
        signedUrl: "https://unexpected.example/storage/v1/object/sign/signed",
      },
      error: null,
    });
    authenticate();
    const outputId = "90000000-0000-4000-8000-000000000002";
    const response = await runEndpoint(
      getAssignmentDownload,
      routes.courseAssignmentDownload.pattern,
      endpointContext(
        `/api/courses/${courseRouteKey}/assignment-downloads/${outputId}?assignmentKey=investigation-flag`,
        { method: "GET" },
        { offering: courseRouteKey, output: outputId },
      ),
    );

    expect(response.status).toBe(503);
    expect(response.headers.get("Location")).toBeNull();
    expectPrivate(response);
  });

  it("submits a challenge answer and returns refreshed progress", async () => {
    authenticate();
    const response = await runEndpoint(
      submitChallenge,
      routes.courseChallenge.pattern,
      endpointContext(
        `/api/courses/${courseRouteKey}/challenge`,
        {
          method: "POST",
          headers: { Origin: origin, "Content-Type": "application/json" },
          body: JSON.stringify({
            type: "flag",
            assignmentKey: "investigation-flag",
            value: "evidence",
            idempotencyKey: "request-1234",
          }),
        },
        { offering: courseRouteKey },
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

  it("binds a workspace flag to the authenticated course assignment and published subpart", async () => {
    authenticate();
    const response = await runEndpoint(
      mutateAssignmentWorkspace,
      routes.courseAssignmentWorkspace.pattern,
      endpointContext(
        `/api/courses/${courseRouteKey}/assignment-workspace`,
        {
          method: "POST",
          headers: { Origin: origin, "Content-Type": "application/json" },
          body: JSON.stringify({
            action: "submit_answer",
            assignmentKey: "investigation-flag",
            subpartKey: "answer",
            value: "flag{candidate}",
            idempotencyKey: "answer-request-0001",
          }),
        },
        { offering: courseRouteKey },
      ),
    );

    expect(response.status).toBe(200);
    expectPrivate(response);
    await expect(response.json()).resolves.toEqual({
      subpartKey: "answer",
      generationId: "90000000-0000-4000-8000-000000000004",
      verdict: "correct",
    });
    expect(dependencies.loadAssignmentProgress).toHaveBeenCalledWith(
      supabase,
      courseRouteKey,
      "investigation-flag",
    );
    expect(dependencies.submitAssignmentAnswer).toHaveBeenCalledWith(supabase, {
      assignmentId: assignmentProgress.assignmentId,
      subpartKey: "answer",
      answer: "flag{candidate}",
      idempotencyKey: "answer-request-0001",
    });
  });

  it("returns overall completion even after the instance stops", async () => {
    authenticate();
    dependencies.loadAssignmentProgress.mockResolvedValueOnce({
      ...assignmentProgress,
      completedSteps: ["answer"],
      generationLocked: true,
      status: "completed",
    });
    const response = await runEndpoint(
      getAssignmentWorkspace,
      routes.courseAssignmentWorkspace.pattern,
      endpointContext(
        `/api/courses/${courseRouteKey}/assignment-workspace?assignmentKey=investigation-flag`,
        { method: "GET" },
        { offering: courseRouteKey },
      ),
    );

    expect(response.status).toBe(200);
    expectPrivate(response);
    await expect(response.json()).resolves.toMatchObject({
      workspace: { state: "stopped" },
      progress: { status: "completed", generationLocked: true },
      answers: [{ subpartKey: "answer", completed: true }],
    });
  });

  it("rejects a workspace from a different assignment version", async () => {
    authenticate();
    const logged = vi.spyOn(console, "error").mockImplementation(() => undefined);
    dependencies.loadAssignmentWorkspaceStatus.mockResolvedValueOnce({
      assignmentId: assignmentProgress.assignmentId,
      assignmentKey: assignmentProgress.assignmentKey,
      assignmentVersion: "other-version",
    });
    const response = await runEndpoint(
      getAssignmentWorkspace,
      routes.courseAssignmentWorkspace.pattern,
      endpointContext(
        `/api/courses/${courseRouteKey}/assignment-workspace?assignmentKey=investigation-flag`,
        { method: "GET" },
        { offering: courseRouteKey },
      ),
    );

    expect(response.status).toBe(503);
    expect(dependencies.loadChallengeConnectionStatus).not.toHaveBeenCalled();
    expect(logged).toHaveBeenCalledOnce();
  });

  it("rejects a workspace subpart not published for the assignment", async () => {
    authenticate();
    const response = await runEndpoint(
      mutateAssignmentWorkspace,
      routes.courseAssignmentWorkspace.pattern,
      endpointContext(
        `/api/courses/${courseRouteKey}/assignment-workspace`,
        {
          method: "POST",
          headers: { Origin: origin, "Content-Type": "application/json" },
          body: JSON.stringify({
            action: "submit_answer",
            assignmentKey: "investigation-flag",
            subpartKey: "other-stage",
            value: "flag{candidate}",
            idempotencyKey: "answer-request-0002",
          }),
        },
        { offering: courseRouteKey },
      ),
    );

    expect(response.status).toBe(404);
    expect(dependencies.submitAssignmentAnswer).not.toHaveBeenCalled();
  });

  it("fails closed if grading returns a different assignment identity", async () => {
    authenticate();
    const logged = vi.spyOn(console, "error").mockImplementation(() => undefined);
    dependencies.submitAssignmentAnswer.mockResolvedValueOnce({
      assignmentId: "90000000-0000-0000-0000-000000000099",
      subpartKey: "answer",
      generationId: "90000000-0000-4000-8000-000000000004",
      verdict: "correct",
    });
    const response = await runEndpoint(
      mutateAssignmentWorkspace,
      routes.courseAssignmentWorkspace.pattern,
      endpointContext(
        `/api/courses/${courseRouteKey}/assignment-workspace`,
        {
          method: "POST",
          headers: { Origin: origin, "Content-Type": "application/json" },
          body: JSON.stringify({
            action: "submit_answer",
            assignmentKey: "investigation-flag",
            subpartKey: "answer",
            value: "flag{candidate}",
            idempotencyKey: "answer-request-0001",
          }),
        },
        { offering: courseRouteKey },
      ),
    );

    expect(response.status).toBe(503);
    await expect(response.json()).resolves.toEqual({
      error: "activity_unavailable",
    });
    expect(logged).toHaveBeenCalledOnce();
  });

  it("reports a database rate limit as a wait instead of an unavailable workspace", async () => {
    authenticate();
    const warned = vi.spyOn(console, "warn").mockImplementation(() => undefined);
    dependencies.requestAssignmentWorkspace.mockRejectedValueOnce(
      new AssignmentRpcError("PT429", "assignment_request_rate_limited", {
        code: "PT429",
        message: "assignment_request_rate_limited",
      }),
    );
    const response = await runEndpoint(
      mutateAssignmentWorkspace,
      routes.courseAssignmentWorkspace.pattern,
      endpointContext(
        `/api/courses/${courseRouteKey}/assignment-workspace`,
        {
          method: "POST",
          headers: { Origin: origin, "Content-Type": "application/json" },
          body: JSON.stringify({
            action: "start",
            assignmentKey: "investigation-flag",
            idempotencyKey: "lab-request-0001",
          }),
        },
        { offering: courseRouteKey },
      ),
    );

    expect(response.status).toBe(429);
    await expect(response.json()).resolves.toEqual({
      error: "assignment_request_rate_limited",
    });
    expect(warned).toHaveBeenCalledWith(
      "[ainigma assignment]",
      expect.objectContaining({
        event: "assignment.rate_limited",
        rpc_code: "PT429",
      }),
    );
  });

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
        redirectTo: `${origin}/auth/callback?next=%2Factivity%2F%3Fview%3Drecent`,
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
      "/login/?error=sign_in_failed&next=%2Fcourses%2Fsecurity-fundamentals%2F",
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

    expect(response.headers.get("Location")).toBe("/login/?error=sign_in_failed&next=%2Fdesk%2F");
  });

  it("treats a callback with no credentials or upstream error as a malformed response", async () => {
    const response = await runEndpoint(
      finishAuthentication,
      routes.authCallback.pattern,
      endpointContext("/auth/callback?next=%2Factivity%2F", { method: "GET" }),
    );

    expect(response.headers.get("Location")).toBe(
      "/login/?error=sign_in_failed&next=%2Factivity%2F",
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

    expect(response.headers.get("Location")).toBe("/login/?error=sign_in_expired&next=%2Fdesk%2F");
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
      "/login/?error=sign_in_failed&next=%2Factivity%2F",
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
