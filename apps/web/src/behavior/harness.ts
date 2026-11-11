// Shared doubles and request helpers for the behavior baseline. Each test file imports
// this module before any application module so the mocks below are registered first.
import type { APIContext, APIRoute, AstroCookies } from "astro";
import { afterEach, beforeEach, expect, vi } from "vite-plus/test";

const dependencies = vi.hoisted(() => ({
  createSignedUrl: vi.fn(),
  getServerSupabaseClient: vi.fn(),
  listCourseAccessRequests: vi.fn(),
  loadCourseMembership: vi.fn(),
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

vi.mock("../lib/supabase/server", () => ({
  getServerSupabaseClient: dependencies.getServerSupabaseClient,
}));

// Generic Vite tests do not install Astro's virtual-module alias.
vi.mock("astro:middleware", async () => import("astro/virtual-modules/middleware.js"));

vi.mock("../lib/learning/course-access", async (importOriginal) => {
  const original = await importOriginal<typeof import("../lib/learning/course-access")>();
  return {
    ...original,
    listCourseAccessRequests: dependencies.listCourseAccessRequests,
    loadCourseMembership: dependencies.loadCourseMembership,
  };
});

vi.mock("../lib/learning/profile", () => ({
  loadStudentProfile: dependencies.loadStudentProfile,
}));

vi.mock("../lib/assignment-workspace/repository", async (importOriginal) => {
  const original = await importOriginal<typeof import("../lib/assignment-workspace/repository")>();
  return {
    ...original,
    loadAssignmentWorkspaceStatus: dependencies.loadAssignmentWorkspaceStatus,
    loadChallengeConnectionStatus: dependencies.loadChallengeConnectionStatus,
    requestAssignmentWorkspace: dependencies.requestAssignmentWorkspace,
    resolveAssignmentDownload: dependencies.resolveAssignmentDownload,
  };
});

vi.mock("../lib/learning/course-catalog-cache", async (importOriginal) => {
  const original = await importOriginal<typeof import("../lib/learning/course-catalog-cache")>();
  return {
    ...original,
    loadCourseCatalogForRequest: dependencies.loadCourseCatalogForRequest,
  };
});

vi.mock("../lib/learning/repository", async (importOriginal) => {
  const original = await importOriginal<typeof import("../lib/learning/repository")>();
  return {
    ...original,
    loadLearningSnapshot: dependencies.loadLearningSnapshot,
  };
});

vi.mock("../lib/progress/assignment-progress", async (importOriginal) => {
  const original = await importOriginal<typeof import("../lib/progress/assignment-progress")>();
  return {
    ...original,
    loadAssignmentProgress: dependencies.loadAssignmentProgress,
    submitAssignmentAnswer: dependencies.submitAssignmentAnswer,
  };
});

import { requestPipelineState } from "../lib/middleware/request-state";
import {
  buildCourseRouteKey,
  parseCourseDefinitionKey,
  parseCourseDefinitionReleaseId,
  parseCourseOfferingKey,
} from "../lib/learning/identifiers";
import type { LearningSnapshot } from "../lib/learning/repository";
import { routes, type AstroRoutePattern } from "../lib/routes";
import { onRequest } from "../middleware";

export const origin = "https://ainigma.test";
export const traceId = "11111111111111111111111111111111";
const traceparent = `00-${traceId}-2222222222222222-01`;
export const authenticatedRequestInit = {
  headers: { Cookie: "sb-project-ref-auth-token=present" },
} satisfies RequestInit;
export const offeringKey = parseCourseOfferingKey("test-course-a-local");
export const courseDefinitionKey = parseCourseDefinitionKey("test-course-a");
export const courseRouteKey = buildCourseRouteKey(courseDefinitionKey, offeringKey);
export const courseDefinitionReleaseId = parseCourseDefinitionReleaseId(
  "60000000-0000-0000-0000-000000000001",
);
export const profile = { displayName: "Ada Learner", firstName: "Ada" };
export const offering = {
  offeringKey,
  courseDefinitionKey,
  courseDefinitionReleaseId,
};
export const membership = {
  offeringKey,
  courseDefinitionKey,
  courseDefinitionReleaseId,
};
export const learning = {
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
export const assignmentProgress = {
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
    },
    rpc: vi.fn(),
    storage: {
      from: vi.fn(() => ({ createSignedUrl: dependencies.createSignedUrl })),
    },
  };
}

export let supabase = createSupabaseDouble();
let supabaseContext: APIContext | undefined;

export function emitSupabaseCacheHeaders(): void {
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

export function createContext(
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

export async function renderPage(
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

export function renderAuthenticatedPage(
  path: string,
  routePattern: AstroRoutePattern,
  params: Record<string, string | undefined> = {},
) {
  return renderPage(path, routePattern, params, 200, authenticatedRequestInit);
}

export function expectPrivate(response: Response) {
  expect(response.headers.get("Cache-Control")?.split(/,\s*/)).toEqual(
    expect.arrayContaining(["private", "no-store"]),
  );
}

export function endpointContext(
  path: string,
  init: RequestInit,
  params: Record<string, string | undefined> = {},
) {
  return createContext(path, init, params).context;
}

export async function runEndpoint(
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
  expectPrivate(response);
  return response;
}

export function authenticate(userId = "user-1") {
  supabase.auth.getClaims.mockResolvedValue({
    data: { claims: { sub: userId } },
    error: null,
  });
}

/** Registers the per-test reset of every double; call once at the top of each test file. */
export function useBehaviorHarness(): void {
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
    supabase.rpc.mockResolvedValue({ data: null, error: null });
    dependencies.getServerSupabaseClient.mockImplementation((context: APIContext) => {
      supabaseContext = context;
      return supabase;
    });
    dependencies.listCourseAccessRequests.mockResolvedValue([]);
    dependencies.loadCourseMembership.mockResolvedValue(membership);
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
}

// vi.hoisted values cannot be exported where they are declared.
export { dependencies };
