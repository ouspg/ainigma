import { describe, expect, it, vi } from "vite-plus/test";
// The harness registers the module doubles, so it is imported before application code.
import {
  authenticate,
  courseRouteKey,
  dependencies,
  expectPrivate,
  learning,
  offering,
  profile,
  renderAuthenticatedPage,
  renderPage,
  supabase,
  traceId,
  useBehaviorHarness,
} from "./harness";
import { routes } from "../lib/routes";

useBehaviorHarness();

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
    expect(dependencies.loadCourseMembership).not.toHaveBeenCalled();
  });

  it("renders authenticated desk with its complete account context", async () => {
    authenticate();

    const { context, response } = await renderAuthenticatedPage("/desk/", routes.desk.pattern);

    expect(response.status).toBe(200);
    expectPrivate(response);
    expect(context.locals.routeContext).toEqual({
      kind: "participant",
      viewer: { kind: "authenticated", userId: "user-1" },
      profile,
      learning,
      offerings: [offering],
    });
    expect(dependencies.loadStudentProfile).toHaveBeenCalledOnce();
    expect(dependencies.loadCourseMembership).not.toHaveBeenCalled();
    expect(dependencies.loadCourseCatalogForRequest).toHaveBeenCalledOnce();
  });

  it("preserves a valid session when its application profile is not provisioned", async () => {
    authenticate();
    vi.spyOn(console, "error").mockImplementation(() => undefined);
    dependencies.loadStudentProfile.mockRejectedValueOnce(
      new Error("Profile unavailable", {
        cause: { code: "PT403", message: "profile_not_provisioned" },
      }),
    );
    const { response } = await renderAuthenticatedPage("/desk/", routes.desk.pattern);
    expect(response.status).toBe(503);
    expectPrivate(response);
    expect(supabase.auth.signOut).not.toHaveBeenCalled();
    expect(response.headers.get("Location")).toBeNull();
  });

  it("renders public course content without participant data for guests", async () => {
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
    expect(dependencies.loadCourseMembership).not.toHaveBeenCalled();
  });

  it("renders enrolled course content with an accepted participant context", async () => {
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
      accessState: "active",
      profile,
      learning,
      offering,
      offerings: [offering],
    });
    expect(dependencies.loadCourseAccessState).toHaveBeenCalledExactlyOnceWith(
      expect.anything(),
      courseRouteKey,
    );
    expect(dependencies.loadCourseMembership).not.toHaveBeenCalled();
  });

  it("shows a participant staff revoked the database's state instead of a request", async () => {
    authenticate();
    dependencies.loadCourseAccessState.mockResolvedValue("revoked");
    dependencies.loadLearningSnapshot.mockResolvedValue({ ...learning, courseOfferings: [] });

    const { context, response } = await renderAuthenticatedPage(
      `/courses/${courseRouteKey}/`,
      routes.course.pattern,
      { offering: courseRouteKey },
    );

    expect(response.status).toBe(200);
    expect(context.locals.routeContext).toMatchObject({ kind: "course", accessState: "revoked" });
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
      "[ainigma]",
      expect.objectContaining({
        event: "supabase.page_context.home.error",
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
    expect(dependencies.getServerSupabaseClient).not.toHaveBeenCalled();
  });
});
