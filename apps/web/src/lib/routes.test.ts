import { readFileSync, readdirSync } from "node:fs";
import { extname, join, relative } from "node:path";
import { fileURLToPath } from "node:url";
import { describe, expect, it } from "vite-plus/test";
import {
  buildCourseRouteKey,
  parseCourseDefinitionKey,
  parseCourseOfferingKey,
} from "./learning/identifiers";
import {
  canonicalPath,
  courseRouteTargetPath,
  courseWeekContentSubpath,
  localizedPath,
  parseCourseWeekContentSubpath,
  resolveAppRoute,
  routePatternUsesParticipantShell,
  routes,
  type AppRouteResolution,
} from "./routes";

const courseRouteKey = buildCourseRouteKey(
  parseCourseDefinitionKey("security-fundamentals"),
  parseCourseOfferingKey("spring-2026"),
);
const pagesDirectory = fileURLToPath(new URL("../pages", import.meta.url));
const pageExtensions = new Set([".astro", ".html", ".js", ".md", ".mdx", ".ts"]);

function collectPageFiles(directory: string): string[] {
  return readdirSync(directory, { withFileTypes: true }).flatMap((entry) => {
    const path = join(directory, entry.name);
    if (entry.isDirectory()) return collectPageFiles(path);
    return pageExtensions.has(extname(entry.name)) ? [path] : [];
  });
}

function sourceRoute(file: string): { kind: "endpoint" | "page"; pattern: string } {
  const extension = extname(file);
  const relativePath = relative(pagesDirectory, file)
    .slice(0, -extension.length)
    .replaceAll("\\", "/");
  const withoutIndex =
    relativePath === "index"
      ? ""
      : relativePath.endsWith("/index")
        ? relativePath.slice(0, -"/index".length)
        : relativePath;
  return {
    kind: extension === ".js" || extension === ".ts" ? "endpoint" : "page",
    pattern: `/${withoutIndex}`,
  };
}

function matchedRoute(resolution: AppRouteResolution) {
  if (resolution.status !== "matched") {
    throw new Error(`Expected matched route, received ${resolution.status}`);
  }
  return resolution.route;
}

describe("application route contract", () => {
  it("generates canonical and localized paths", () => {
    expect(routes.course.path({ courseRouteKey })).toBe(
      "/courses/security-fundamentals-spring-2026/",
    );
    expect(routes.courseWeek.path({ courseRouteKey, week: "week 04" })).toBe(
      "/courses/security-fundamentals-spring-2026/week%2004/",
    );
    expect(
      courseRouteTargetPath({
        route: "courseWeekContent",
        content: "readings/part 1",
        courseRouteKey,
        week: "week-04",
      }),
    ).toBe("/courses/security-fundamentals-spring-2026/week-04/readings/part%201/");
    expect(localizedPath("fi", routes.course.path({ courseRouteKey }))).toBe(
      "/fi/courses/security-fundamentals-spring-2026/",
    );
    expect(routes.courseAssignmentWorkspace.path({ courseRouteKey })).toBe(
      "/api/courses/security-fundamentals-spring-2026/assignment-workspace",
    );
    expect(routes.courseAssignmentWorkspace.path({ courseRouteKey })).toBe(
      "/api/courses/security-fundamentals-spring-2026/assignment-workspace",
    );
    expect(
      routes.courseAssignmentDownload.path({
        courseRouteKey,
        assignmentKey: "packet triage",
        outputId: "70000000-0000-4000-8000-000000000001",
      }),
    ).toBe(
      "/api/courses/security-fundamentals-spring-2026/assignment-downloads/70000000-0000-4000-8000-000000000001?assignmentKey=packet%20triage",
    );
    expect(routes.courseRepository.path({ courseRouteKey })).toBe(
      "/api/courses/security-fundamentals-spring-2026/repository",
    );
    expect(routes.activityFeed.path()).toBe("/api/activity");
    expect(courseWeekContentSubpath({ kind: "reading", slug: "part 1" })).toBe("readings/part 1");
    expect(parseCourseWeekContentSubpath("readings/part 1")).toEqual({
      kind: "reading",
      slug: "part 1",
    });
    expect(parseCourseWeekContentSubpath("readings/nested/part")).toBeNull();
  });

  it("normalizes locale prefixes without changing query strings or fragments", () => {
    expect(canonicalPath("/fi/desk/?week=4#today")).toBe("/desk/?week=4#today");
    expect(localizedPath("en", "/fi/activity/")).toBe("/activity/");
  });

  it("resolves Astro patterns and trusted params into typed page policies", () => {
    expect(matchedRoute(resolveAppRoute(routes.home.pattern, {}, "GET"))).toMatchObject({
      id: "home",
      kind: "page",
      profile: "accountAwareHome",
    });
    expect(matchedRoute(resolveAppRoute(routes.login.pattern, {}, "GET"))).toMatchObject({
      id: "login",
      profile: "guestOnly",
    });
    expect(
      matchedRoute(
        resolveAppRoute(
          routes.courseWeekContent.pattern,
          { offering: courseRouteKey, week: "week-04", content: "readings/part-1" },
          "GET",
        ),
      ),
    ).toMatchObject({
      id: "courseWeekContent",
      profile: "publicCourse",
      params: { location: { kind: "reading", slug: "part-1" }, courseRouteKey, week: "week-04" },
    });
  });

  it("rejects route input the registry cannot parse before any page runs", () => {
    expect(
      resolveAppRoute(
        routes.courseWeekContent.pattern,
        { offering: courseRouteKey, week: "week-04", content: "readings/nested/part" },
        "GET",
      ).status,
    ).toBe("invalidParams");
    expect(
      matchedRoute(resolveAppRoute(routes.status.pattern, { code: "503" }, "GET")),
    ).toMatchObject({ id: "status", params: { status: 503 } });
    expect(resolveAppRoute(routes.status.pattern, { code: "418" }, "GET").status).toBe(
      "invalidParams",
    );
  });

  it("assigns endpoint policy per method and rejects unsupported methods", () => {
    expect(
      matchedRoute(
        resolveAppRoute(
          routes.courseAssignmentWorkspace.pattern,
          { offering: courseRouteKey },
          "GET",
        ),
      ),
    ).toMatchObject({
      method: "GET",
      profile: "courseMember",
      authPolicy: "courseMember",
      bodyPolicy: "none",
    });
    expect(
      matchedRoute(
        resolveAppRoute(
          routes.courseAssignmentWorkspace.pattern,
          { offering: courseRouteKey },
          "POST",
        ),
      ),
    ).toMatchObject({
      method: "POST",
      profile: "courseMember",
      authPolicy: "courseMember",
      bodyPolicy: "json",
    });
    expect(matchedRoute(resolveAppRoute(routes.activityFeed.pattern, {}, "GET"))).toMatchObject({
      method: "GET",
      profile: "authenticated",
      authPolicy: "authenticated",
      bodyPolicy: "none",
    });
    expect(matchedRoute(resolveAppRoute(routes.activityClear.pattern, {}, "POST"))).toMatchObject({
      method: "POST",
      profile: "authenticated",
      authPolicy: "authenticated",
      bodyPolicy: "json",
    });
    expect(
      matchedRoute(resolveAppRoute(routes.activityRealtimeSession.pattern, {}, "POST")),
    ).toMatchObject({
      method: "POST",
      profile: "authenticated",
      cache: "privateNoStore",
    });
    expect(matchedRoute(resolveAppRoute(routes.authSignOut.pattern, {}, "POST"))).toMatchObject({
      method: "POST",
      profile: "authProtocol",
      authPolicy: "public",
      bodyPolicy: "formOrJson",
    });

    expect(
      resolveAppRoute(
        routes.courseAssignmentWorkspace.pattern,
        { offering: courseRouteKey },
        "DELETE",
      ),
    ).toEqual({
      status: "methodNotAllowed",
      id: "courseAssignmentWorkspace",
      allowedMethods: ["GET", "HEAD", "POST"],
      pattern: routes.courseAssignmentWorkspace.pattern,
    });
  });

  it("fails closed for invalid, unknown, and only explicitly bypassed internal patterns", () => {
    expect(
      resolveAppRoute(routes.course.pattern, { offering: "not a valid key" }, "GET"),
    ).toMatchObject({ status: "invalidParams", route: { id: "course" } });
    expect(resolveAppRoute("/new-unregistered-page", {}, "GET")).toEqual({
      status: "unregistered",
      pattern: "/new-unregistered-page",
    });
    expect(resolveAppRoute("/_image", {}, "GET")).toEqual({
      status: "internal",
      pattern: "/_image",
    });
    expect(resolveAppRoute("/_actions/[...path]", {}, "POST")).toEqual({
      status: "unregistered",
      pattern: "/_actions/[...path]",
    });
  });

  it("derives the participant shell from the selected route pattern", () => {
    expect(routePatternUsesParticipantShell(routes.announcements.pattern)).toBe(true);
    expect(routePatternUsesParticipantShell(routes.course.pattern)).toBe(true);
    expect(routePatternUsesParticipantShell(routes.login.pattern)).toBe(false);
    expect(routePatternUsesParticipantShell(routes.courseAssignmentWorkspace.pattern)).toBe(false);
  });

  it("registers every source page exactly once plus the explicit development route", () => {
    const sourceRoutes = collectPageFiles(pagesDirectory)
      .map(sourceRoute)
      .sort((left, right) => left.pattern.localeCompare(right.pattern));
    const registeredPatterns = Object.values(routes).map((route) => route.pattern);
    const productionRoutes = Object.values(routes)
      .filter((route) => route.pattern !== routes.authLocal.pattern)
      .map(({ kind, pattern }) => ({ kind, pattern }))
      .sort((left, right) => left.pattern.localeCompare(right.pattern));

    expect(new Set(registeredPatterns).size).toBe(registeredPatterns.length);
    expect(productionRoutes).toEqual(sourceRoutes);
    expect(routes.authLocal).toMatchObject({
      kind: "endpoint",
      pattern: "/auth/local",
      methods: { POST: { profile: "authProtocol" } },
    });
  });

  it("prerenders the static public pages and never a page that varies per request", () => {
    for (const file of collectPageFiles(pagesDirectory)) {
      const { pattern } = sourceRoute(file);
      const route = Object.values(routes).find((candidate) => candidate.pattern === pattern);
      const cache = route?.kind === "page" ? route.cache : undefined;
      const prerendered = /^export const prerender = true;$/m.test(readFileSync(file, "utf8"));
      // A build-time page cannot vary per request, so only a public page policy may prerender.
      if (prerendered) expect({ pattern, cache }).toEqual({ pattern, cache: "public" });
      if (route?.kind === "page" && route.profile === "staticPublic") {
        expect({ pattern, prerendered }).toEqual({ pattern, prerendered: true });
      }
    }
  });
});
