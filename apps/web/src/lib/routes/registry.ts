import { courseAssetUrl, courseFilePreviewUrl } from "../learning/course-asset-path";
import type { CoursePageName } from "../learning/course-grammar";
import { isCourseRouteKey, type CourseRouteKey } from "../learning/identifiers";
import {
  asAppPath,
  defineRoute,
  endpointPolicy,
  routePolicy,
  type AstroRouteParams,
  type RouteContract,
} from "./policy";

function encodeSegment(value: string): string {
  return encodeURIComponent(value);
}

function encodeSubpath(value: string): string {
  return value.split("/").map(encodeSegment).join("/");
}

function courseFilePathParams(params: AstroRouteParams): { readonly path: string } | null {
  const path = requiredParam(params, "path");
  return path ? { path } : null;
}

export type CourseWeekContentLocation =
  | { readonly kind: "task"; readonly slug: string }
  | { readonly kind: "reading"; readonly slug: string };

export function courseWeekContentSubpath(location: CourseWeekContentLocation): string {
  if (!location.slug || location.slug.includes("/")) {
    throw new Error(`Invalid ${location.kind} slug: ${location.slug}`);
  }
  return location.kind === "reading" ? `readings/${location.slug}` : location.slug;
}

export function parseCourseWeekContentSubpath(value: string): CourseWeekContentLocation | null {
  const parts = value.split("/");
  if (parts.length === 1 && parts[0]) return { kind: "task", slug: parts[0] };
  return parts.length === 2 && parts[0] === "readings" && parts[1]
    ? { kind: "reading", slug: parts[1] }
    : null;
}

/** The statuses the error page renders; any other code resolves as invalid and shows 404. */
const errorStatuses = [403, 404, 500, 503] as const;
export type ErrorStatus = (typeof errorStatuses)[number];

const emptyParams = Object.freeze({});

function noParams(_params: AstroRouteParams): typeof emptyParams {
  return emptyParams;
}

function requiredParam(params: AstroRouteParams, name: string): string | null {
  const value = params[name];
  return value && value.length > 0 ? value : null;
}

function courseRouteParams(
  params: AstroRouteParams,
): { readonly courseRouteKey: CourseRouteKey } | null {
  const courseRouteKey = requiredParam(params, "offering");
  return courseRouteKey && isCourseRouteKey(courseRouteKey) ? { courseRouteKey } : null;
}

function coursePageParams<const Page extends CoursePageName>(
  params: AstroRouteParams,
  page: Page,
): { readonly courseRouteKey: CourseRouteKey; readonly page: Page } | null {
  const offering = courseRouteParams(params);
  return offering ? { ...offering, page } : null;
}

function courseWeekParams(
  params: AstroRouteParams,
): { readonly courseRouteKey: CourseRouteKey; readonly week: string } | null {
  const offering = courseRouteParams(params);
  const week = requiredParam(params, "week");
  return offering && week ? { ...offering, week } : null;
}

function courseWeekContentParams(params: AstroRouteParams): {
  readonly courseRouteKey: CourseRouteKey;
  readonly location: CourseWeekContentLocation;
  readonly week: string;
} | null {
  const week = courseWeekParams(params);
  const content = requiredParam(params, "content");
  const location = content ? parseCourseWeekContentSubpath(content) : null;
  return week && location ? { ...week, location } : null;
}

/**
 * The authoritative application route registry. Astro remains the router; this registry assigns
 * one typed security and response policy to each pattern selected by Astro.
 */
export const routes = {
  home: defineRoute({
    kind: "page",
    pattern: "/",
    ...routePolicy("accountAwareHome"),
    path: () => asAppPath("/"),
    parseParams: noParams,
  }),
  notFound: defineRoute({
    kind: "page",
    pattern: "/404",
    ...routePolicy("errorPage"),
    path: () => asAppPath("/404/"),
    parseParams: noParams,
  }),
  serverError: defineRoute({
    kind: "page",
    pattern: "/500",
    ...routePolicy("errorPage"),
    path: () => asAppPath("/500/"),
    parseParams: noParams,
  }),
  about: defineRoute({
    kind: "page",
    pattern: "/about",
    ...routePolicy("staticPublic"),
    path: () => asAppPath("/about/"),
    parseParams: noParams,
  }),
  privacy: defineRoute({
    kind: "page",
    pattern: "/privacy",
    ...routePolicy("staticPublic"),
    path: () => asAppPath("/privacy/"),
    parseParams: noParams,
  }),
  login: defineRoute({
    kind: "page",
    pattern: "/login",
    ...routePolicy("guestOnly"),
    path: () => asAppPath("/login/"),
    parseParams: noParams,
  }),
  authStart: defineRoute({
    kind: "endpoint",
    pattern: "/auth/start",
    methods: { POST: endpointPolicy("authProtocol", "form") },
    path: () => asAppPath("/auth/start"),
    parseParams: noParams,
  }),
  authCallback: defineRoute({
    kind: "endpoint",
    pattern: "/auth/callback",
    methods: { GET: endpointPolicy("authProtocol", "none") },
    path: () => asAppPath("/auth/callback"),
    parseParams: noParams,
  }),
  authSignOut: defineRoute({
    kind: "endpoint",
    pattern: "/auth/sign-out",
    methods: { POST: endpointPolicy("authProtocol", "formOrJson") },
    path: () => asAppPath("/auth/sign-out"),
    parseParams: noParams,
  }),
  authLocal: defineRoute({
    kind: "endpoint",
    pattern: "/auth/local",
    methods: { POST: endpointPolicy("authProtocol", "form") },
    path: () => asAppPath("/auth/local"),
    parseParams: noParams,
  }),
  status: defineRoute({
    kind: "page",
    pattern: "/status/[code]",
    ...routePolicy("errorPage"),
    path: ({ status }: { status: ErrorStatus }) => asAppPath(`/status/${status}/`),
    parseParams: (params) => {
      const code = requiredParam(params, "code");
      const status = errorStatuses.find((candidate) => String(candidate) === code);
      return status ? { status } : null;
    },
  }),
  desk: defineRoute({
    kind: "page",
    pattern: "/desk",
    ...routePolicy("authenticatedParticipant"),
    path: () => asAppPath("/desk/"),
    parseParams: noParams,
  }),
  staff: defineRoute({
    kind: "page",
    pattern: "/staff",
    ...routePolicy("authenticatedStaff"),
    path: () => asAppPath("/staff/"),
    parseParams: noParams,
  }),
  activity: defineRoute({
    kind: "page",
    pattern: "/activity",
    ...routePolicy("authenticatedParticipant"),
    path: () => asAppPath("/activity/"),
    parseParams: noParams,
  }),
  announcements: defineRoute({
    kind: "page",
    pattern: "/announcements",
    ...routePolicy("authenticatedParticipant"),
    path: () => asAppPath("/announcements/"),
    parseParams: noParams,
  }),
  course: defineRoute({
    kind: "page",
    pattern: "/courses/[offering]",
    ...routePolicy("publicCourse"),
    path: ({ courseRouteKey }: { courseRouteKey: CourseRouteKey }) =>
      asAppPath(`/courses/${encodeSegment(courseRouteKey)}/`),
    parseParams: courseRouteParams,
  }),
  courseAnnouncements: defineRoute({
    kind: "page",
    pattern: "/courses/[offering]/announcements",
    ...routePolicy("publicCourse"),
    path: ({ courseRouteKey }: { courseRouteKey: CourseRouteKey }) =>
      asAppPath(`/courses/${encodeSegment(courseRouteKey)}/announcements/`),
    parseParams: (params) => coursePageParams(params, "announcements"),
  }),
  courseMaterials: defineRoute({
    kind: "page",
    pattern: "/courses/[offering]/materials",
    ...routePolicy("publicCourse"),
    path: ({ courseRouteKey }: { courseRouteKey: CourseRouteKey }) =>
      asAppPath(`/courses/${encodeSegment(courseRouteKey)}/materials/`),
    parseParams: (params) => coursePageParams(params, "materials"),
  }),
  courseWeek: defineRoute({
    kind: "page",
    pattern: "/courses/[offering]/[week]",
    ...routePolicy("publicCourse"),
    path: ({ courseRouteKey, week }: { courseRouteKey: CourseRouteKey; week: string }) =>
      asAppPath(`/courses/${encodeSegment(courseRouteKey)}/${encodeSegment(week)}/`),
    parseParams: courseWeekParams,
  }),
  courseWeekContent: defineRoute({
    kind: "page",
    pattern: "/courses/[offering]/[week]/[...content]",
    ...routePolicy("publicCourse"),
    path: ({
      courseRouteKey,
      content,
      week,
    }: {
      content: string;
      courseRouteKey: CourseRouteKey;
      week: string;
    }) =>
      asAppPath(
        `/courses/${encodeSegment(courseRouteKey)}/${encodeSegment(week)}/${encodeSubpath(content)}/`,
      ),
    parseParams: courseWeekContentParams,
  }),
  activityFeed: defineRoute({
    kind: "endpoint",
    pattern: "/api/activity",
    methods: { GET: endpointPolicy("authenticated", "none") },
    path: () => asAppPath("/api/activity"),
    parseParams: noParams,
  }),
  activityClear: defineRoute({
    kind: "endpoint",
    pattern: "/api/activity/clear",
    methods: { POST: endpointPolicy("authenticated", "json") },
    path: () => asAppPath("/api/activity/clear"),
    parseParams: noParams,
  }),
  activityRealtimeSession: defineRoute({
    kind: "endpoint",
    pattern: "/api/activity/realtime-session",
    methods: { POST: endpointPolicy("authenticated", "json") },
    path: () => asAppPath("/api/activity/realtime-session"),
    parseParams: noParams,
  }),
  courseAccessRequest: defineRoute({
    kind: "endpoint",
    pattern: "/api/courses/[offering]/access-request",
    methods: { POST: endpointPolicy("authenticated", "none") },
    path: ({ courseRouteKey }: { courseRouteKey: CourseRouteKey }) =>
      asAppPath(`/api/courses/${encodeSegment(courseRouteKey)}/access-request`),
    parseParams: courseRouteParams,
  }),
  courseRepository: defineRoute({
    kind: "endpoint",
    pattern: "/api/courses/[offering]/repository",
    methods: { POST: endpointPolicy("courseMember", "none") },
    path: ({ courseRouteKey }: { courseRouteKey: CourseRouteKey }) =>
      asAppPath(`/api/courses/${encodeSegment(courseRouteKey)}/repository`),
    parseParams: courseRouteParams,
  }),
  courseTaskWorkspace: defineRoute({
    kind: "endpoint",
    pattern: "/api/courses/[offering]/assignment-workspace",
    methods: {
      GET: endpointPolicy("courseMember", "none"),
      POST: endpointPolicy("courseMember", "json"),
    },
    path: ({ courseRouteKey }: { courseRouteKey: CourseRouteKey }) =>
      asAppPath(`/api/courses/${encodeSegment(courseRouteKey)}/assignment-workspace`),
    parseParams: courseRouteParams,
  }),
  courseTaskDownload: defineRoute({
    kind: "endpoint",
    pattern: "/api/courses/[offering]/assignment-downloads/[output]",
    methods: { GET: endpointPolicy("courseMember", "none") },
    path: ({
      courseRouteKey,
      taskKey,
      outputId,
    }: {
      courseRouteKey: CourseRouteKey;
      taskKey: string;
      outputId: string;
    }) =>
      asAppPath(
        `/api/courses/${encodeSegment(courseRouteKey)}/assignment-downloads/${encodeSegment(outputId)}?taskKey=${encodeSegment(taskKey)}`,
      ),
    parseParams: courseRouteParams,
  }),
  courseAsset: defineRoute({
    kind: "endpoint",
    pattern: "/course-assets/[...path]",
    methods: { GET: endpointPolicy("publicCourseAsset", "none") },
    path: ({ path }: { path: string }) => courseAssetUrl(path),
    parseParams: courseFilePathParams,
  }),
  courseFilePreview: defineRoute({
    kind: "endpoint",
    pattern: "/course-file-previews/[...path]",
    methods: { GET: endpointPolicy("publicCourseAsset", "none") },
    path: ({ path }: { path: string }) => courseFilePreviewUrl(path),
    parseParams: courseFilePathParams,
  }),
} as const satisfies Readonly<Record<string, RouteContract & { readonly path: unknown }>>;
