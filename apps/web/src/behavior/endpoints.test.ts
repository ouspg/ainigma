import { describe, expect, it, vi } from "vite-plus/test";
// The harness registers the module doubles, so it is imported before application code.
import {
  assignmentProgress,
  authenticate,
  courseRouteKey,
  dependencies,
  endpointContext,
  expectPrivate,
  offeringKey,
  origin,
  runEndpoint,
  supabase,
  useBehaviorHarness,
} from "./harness";
import { PublicRpcError } from "../lib/supabase/rpc";
import { routes } from "../lib/routes";
import { POST as requestCourseAccess } from "../pages/api/courses/[offering]/access-request";
import { POST as requestCourseRepository } from "../pages/api/courses/[offering]/repository";
import { GET as getAssignmentDownload } from "../pages/api/courses/[offering]/assignment-downloads/[output]";
import {
  GET as getAssignmentWorkspace,
  POST as mutateAssignmentWorkspace,
} from "../pages/api/courses/[offering]/assignment-workspace";
import { POST as signOut } from "../pages/auth/sign-out";
import { POST as startAuthentication } from "../pages/auth/start";

useBehaviorHarness();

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
      workspaceResponse,
      authResponse,
      signOutResponse,
    ]) {
      expect(response.status).toBe(403);
      expectPrivate(response);
    }
    expect(dependencies.getServerSupabaseClient).not.toHaveBeenCalled();
  });

  it("rejects a JSON mutation without the JSON media type", async () => {
    const response = await runEndpoint(
      mutateAssignmentWorkspace,
      routes.courseAssignmentWorkspace.pattern,
      endpointContext(
        `/api/courses/${courseRouteKey}/assignment-workspace`,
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
    expect(dependencies.getServerSupabaseClient).not.toHaveBeenCalled();
  });

  it("creates an authenticated course access request and returns to a local referrer", async () => {
    authenticate();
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
    expect(supabase.rpc).toHaveBeenCalledWith("request_offering_access", {
      p_offering_route_key: courseRouteKey,
    });
    expect(supabase.rpc).toHaveBeenCalledOnce();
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
    expect(supabase.rpc).toHaveBeenCalledWith("request_my_offering_repository", {
      p_offering_route_key: courseRouteKey,
    });
  });

  it("loads assignment progress only after authentication and membership", async () => {
    authenticate();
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
    expect(dependencies.loadCourseMembership).toHaveBeenCalledOnce();
    expect(dependencies.loadAssignmentProgress).toHaveBeenCalledWith(
      supabase,
      courseRouteKey,
      "investigation-flag",
    );
  });

  it("requires course membership before loading assignment progress", async () => {
    authenticate();
    dependencies.loadCourseMembership.mockResolvedValue(null);

    const response = await runEndpoint(
      getAssignmentWorkspace,
      routes.courseAssignmentWorkspace.pattern,
      endpointContext(
        `/api/courses/${courseRouteKey}/assignment-workspace?assignmentKey=investigation-flag`,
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
      error: "service_unavailable",
    });
    expect(logged).toHaveBeenCalledOnce();
  });

  it("reports a database rate limit as a wait instead of an unavailable workspace", async () => {
    authenticate();
    const warned = vi.spyOn(console, "warn").mockImplementation(() => undefined);
    dependencies.requestAssignmentWorkspace.mockRejectedValueOnce(
      new PublicRpcError(
        "The assignment service is unavailable.",
        "PT429",
        "assignment_request_rate_limited",
        { code: "PT429", message: "assignment_request_rate_limited" },
      ),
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
      "[ainigma]",
      expect.objectContaining({
        event: "supabase.rpc.rate_limited",
        rpc_code: "PT429",
      }),
    );
  });
});
