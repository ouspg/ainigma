import { defaultLocale, locales, type Locale } from "./i18n";
import { courseAssetUrl, courseFilePreviewUrl } from "./learning/course-asset-path";
import type { CoursePageName } from "./learning/course-grammar";
import { isCourseRouteKey, type CourseRouteKey } from "./learning/identifiers";

export type AppPath = `/${string}`;
export type AstroRoutePattern = `/${string}`;
export type RouteCacheProfile = "public" | "privateNoStore";
export type RouteShellProfile = "none" | "learner";
type PageRouteProfile =
  | "staticPublic"
  | "accountAwareHome"
  | "guestOnly"
  | "authenticatedLearner"
  | "publicCourse"
  | "errorPage";
type EndpointRouteProfile = "authProtocol" | "authenticated" | "courseMember" | "publicCourseAsset";
export type RouteProfile = PageRouteProfile | EndpointRouteProfile;
export type EndpointMethod = "GET" | "POST";
export type EndpointAuthPolicy = "public" | "authenticated" | "courseMember";
export type EndpointBodyPolicy = "none" | "json" | "form" | "formOrJson";
export type AstroRouteParams = Readonly<Record<string, string | undefined>>;
export type { CoursePageName };

const profilePolicies = {
  staticPublic: { cache: "public", shell: "none" },
  accountAwareHome: { cache: "privateNoStore", shell: "none" },
  guestOnly: { cache: "privateNoStore", shell: "none" },
  authProtocol: { cache: "privateNoStore", shell: "none", authPolicy: "public" },
  authenticated: { cache: "privateNoStore", shell: "none", authPolicy: "authenticated" },
  authenticatedLearner: { cache: "privateNoStore", shell: "learner" },
  publicCourse: { cache: "privateNoStore", shell: "learner" },
  courseMember: { cache: "privateNoStore", shell: "none", authPolicy: "courseMember" },
  publicCourseAsset: { cache: "public", shell: "none", authPolicy: "public" },
  errorPage: { cache: "public", shell: "none" },
} as const satisfies Record<
  PageRouteProfile,
  { readonly cache: RouteCacheProfile; readonly shell: RouteShellProfile }
> &
  Record<
    EndpointRouteProfile,
    {
      readonly cache: RouteCacheProfile;
      readonly shell: "none";
      readonly authPolicy: EndpointAuthPolicy;
    }
  >;

type RoutePolicy<Profile extends RouteProfile = RouteProfile> = Profile extends RouteProfile
  ? { readonly profile: Profile } & (typeof profilePolicies)[Profile]
  : never;

type EndpointMethods =
  | {
      readonly GET: RoutePolicy<EndpointRouteProfile> & { readonly bodyPolicy: "none" };
      readonly POST?: RoutePolicy<EndpointRouteProfile> & {
        readonly bodyPolicy: EndpointBodyPolicy;
      };
    }
  | {
      readonly GET?: RoutePolicy<EndpointRouteProfile> & { readonly bodyPolicy: "none" };
      readonly POST: RoutePolicy<EndpointRouteProfile> & {
        readonly bodyPolicy: EndpointBodyPolicy;
      };
    };

interface RouteContractBase {
  readonly kind: "page" | "endpoint";
  readonly pattern: AstroRoutePattern;
  readonly parseParams: (params: AstroRouteParams) => Readonly<Record<string, unknown>> | null;
}

type RouteContract =
  | (RouteContractBase & RoutePolicy<PageRouteProfile> & { readonly kind: "page" })
  | (RouteContractBase & {
      readonly kind: "endpoint";
      readonly methods: EndpointMethods;
    });

function routePolicy<const Profile extends RouteProfile>(profile: Profile): RoutePolicy<Profile> {
  return { profile, ...profilePolicies[profile] } as RoutePolicy<Profile>;
}

function endpointPolicy<
  const Profile extends EndpointRouteProfile,
  const Body extends EndpointBodyPolicy,
>(profile: Profile, bodyPolicy: Body) {
  return { ...routePolicy(profile), bodyPolicy };
}

function defineRoute<const Contract extends RouteContract, PathArguments extends unknown[]>(
  contract: Contract & { readonly path: (...arguments_: PathArguments) => AppPath },
): Contract & { readonly path: (...arguments_: PathArguments) => AppPath } {
  return contract;
}

function asAppPath(value: string): AppPath {
  if (!value.startsWith("/") || value.startsWith("//")) {
    throw new Error(`Invalid application path: ${value}`);
  }
  return value as AppPath;
}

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
  | { readonly kind: "assignment"; readonly slug: string }
  | { readonly kind: "reading"; readonly slug: string };

export function courseWeekContentSubpath(location: CourseWeekContentLocation): string {
  if (!location.slug || location.slug.includes("/")) {
    throw new Error(`Invalid ${location.kind} slug: ${location.slug}`);
  }
  return location.kind === "reading" ? `readings/${location.slug}` : location.slug;
}

export function parseCourseWeekContentSubpath(value: string): CourseWeekContentLocation | null {
  const parts = value.split("/");
  if (parts.length === 1 && parts[0]) return { kind: "assignment", slug: parts[0] };
  return parts.length === 2 && parts[0] === "readings" && parts[1]
    ? { kind: "reading", slug: parts[1] }
    : null;
}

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
  readonly content: string;
  readonly courseRouteKey: CourseRouteKey;
  readonly week: string;
} | null {
  const week = courseWeekParams(params);
  const content = requiredParam(params, "content");
  return week && content ? { ...week, content } : null;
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
    path: ({ code }: { code: string }) => asAppPath(`/status/${encodeSegment(code)}/`),
    parseParams: (params) => {
      const code = requiredParam(params, "code");
      return code ? { code } : null;
    },
  }),
  desk: defineRoute({
    kind: "page",
    pattern: "/desk",
    ...routePolicy("authenticatedLearner"),
    path: () => asAppPath("/desk/"),
    parseParams: noParams,
  }),
  activity: defineRoute({
    kind: "page",
    pattern: "/activity",
    ...routePolicy("authenticatedLearner"),
    path: () => asAppPath("/activity/"),
    parseParams: noParams,
  }),
  announcements: defineRoute({
    kind: "page",
    pattern: "/announcements",
    ...routePolicy("authenticatedLearner"),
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
  courseChallenge: defineRoute({
    kind: "endpoint",
    pattern: "/api/courses/[offering]/challenge",
    methods: {
      GET: endpointPolicy("courseMember", "none"),
      POST: endpointPolicy("courseMember", "json"),
    },
    path: ({ courseRouteKey }: { courseRouteKey: CourseRouteKey }) =>
      asAppPath(`/api/courses/${encodeSegment(courseRouteKey)}/challenge`),
    parseParams: courseRouteParams,
  }),
  courseAssignmentWorkspace: defineRoute({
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
  courseAssignmentDownload: defineRoute({
    kind: "endpoint",
    pattern: "/api/courses/[offering]/assignment-downloads/[output]",
    methods: { GET: endpointPolicy("courseMember", "none") },
    path: ({
      courseRouteKey,
      assignmentKey,
      outputId,
    }: {
      courseRouteKey: CourseRouteKey;
      assignmentKey: string;
      outputId: string;
    }) =>
      asAppPath(
        `/api/courses/${encodeSegment(courseRouteKey)}/assignment-downloads/${encodeSegment(outputId)}?assignmentKey=${encodeSegment(assignmentKey)}`,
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

type Routes = typeof routes;
export type RouteId = keyof Routes;
type PageRouteId = {
  [Id in RouteId]: Routes[Id]["kind"] extends "page" ? Id : never;
}[RouteId];
type EndpointRouteId = Exclude<RouteId, PageRouteId>;
type ParsedRouteParams<Id extends RouteId> = NonNullable<ReturnType<Routes[Id]["parseParams"]>>;

type PageRouteMatch<Id extends PageRouteId> = Id extends PageRouteId
  ? {
      readonly id: Id;
      readonly kind: "page";
      readonly params: ParsedRouteParams<Id>;
      readonly pattern: Routes[Id]["pattern"];
    } & Pick<Routes[Id], "cache" | "profile" | "shell">
  : never;

type EndpointRouteMatch<Id extends EndpointRouteId> = Id extends EndpointRouteId
  ? {
      [Method in keyof Routes[Id]["methods"] & EndpointMethod]: {
        readonly id: Id;
        readonly kind: "endpoint";
        readonly method: Method;
        readonly params: ParsedRouteParams<Id>;
        readonly pattern: Routes[Id]["pattern"];
      } & Routes[Id]["methods"][Method];
    }[keyof Routes[Id]["methods"] & EndpointMethod]
  : never;

export type AppPageRouteMatch = PageRouteMatch<PageRouteId>;
export type AppEndpointRouteMatch = EndpointRouteMatch<EndpointRouteId>;
export type AppRouteMatch = AppPageRouteMatch | AppEndpointRouteMatch;
export type AppRoutePolicyMatch = AppRouteMatch extends infer Match
  ? Match extends AppRouteMatch
    ? Omit<Match, "params">
    : never
  : never;

export type AppRouteResolution =
  | { readonly status: "matched"; readonly route: AppRouteMatch }
  | { readonly status: "invalidParams"; readonly route: AppRoutePolicyMatch }
  | {
      readonly status: "methodNotAllowed";
      readonly id: EndpointRouteId;
      readonly allowedMethods: readonly string[];
      readonly pattern: AstroRoutePattern;
    }
  | { readonly status: "internal"; readonly pattern: InternalRoutePattern }
  | { readonly status: "unregistered"; readonly pattern: string };

interface RouteRegistration {
  readonly id: RouteId;
  readonly definition: RouteContract;
}

const internalRoutePatterns = ["/_image", "/_server-islands/[name]"] as const;
type InternalRoutePattern = (typeof internalRoutePatterns)[number];
const internalRoutePatternSet = new Set<string>(internalRoutePatterns);
const routeByPattern = new Map<string, RouteRegistration>();

for (const [id, definition] of Object.entries(routes) as Array<[RouteId, Routes[RouteId]]>) {
  if (routeByPattern.has(definition.pattern)) {
    throw new Error(`Duplicate application route pattern: ${definition.pattern}`);
  }
  routeByPattern.set(definition.pattern, { id, definition });
}

function normalizeEndpointMethod(method: string): EndpointMethod | null {
  const normalized = method.toUpperCase();
  if (normalized === "HEAD") return "GET";
  return normalized === "GET" || normalized === "POST" ? normalized : null;
}

function allowedEndpointMethods(
  definition: Extract<RouteContract, { kind: "endpoint" }>,
): string[] {
  const methods = Object.keys(definition.methods);
  return methods.includes("GET")
    ? ["GET", "HEAD", ...methods.filter((method) => method !== "GET")]
    : methods;
}

/** Resolve only Astro-selected patterns; request pathnames are never used for authorization. */
export function resolveAppRoute(
  routePattern: string,
  params: AstroRouteParams,
  requestMethod: string,
): AppRouteResolution {
  if (internalRoutePatternSet.has(routePattern)) {
    return { status: "internal", pattern: routePattern as InternalRoutePattern };
  }

  const registration = routeByPattern.get(routePattern);
  if (!registration) return { status: "unregistered", pattern: routePattern };

  const { definition, id } = registration;
  if (definition.kind === "page") {
    const route = {
      id,
      kind: definition.kind,
      pattern: definition.pattern,
      profile: definition.profile,
      cache: definition.cache,
      shell: definition.shell,
    } as AppRoutePolicyMatch;
    const parsedParams = definition.parseParams(params);
    return parsedParams
      ? { status: "matched", route: { ...route, params: parsedParams } as AppRouteMatch }
      : { status: "invalidParams", route };
  }

  const method = normalizeEndpointMethod(requestMethod);
  const policy = method ? definition.methods[method] : undefined;
  if (!method || !policy) {
    return {
      status: "methodNotAllowed",
      id: id as EndpointRouteId,
      allowedMethods: allowedEndpointMethods(definition),
      pattern: definition.pattern,
    };
  }

  const route = {
    id,
    kind: definition.kind,
    method,
    pattern: definition.pattern,
    ...policy,
  } as AppRoutePolicyMatch;
  const parsedParams = definition.parseParams(params);
  return parsedParams
    ? { status: "matched", route: { ...route, params: parsedParams } as AppRouteMatch }
    : { status: "invalidParams", route };
}

export function routePatternUsesLearnerShell(routePattern: string): boolean {
  const definition = routeByPattern.get(routePattern)?.definition;
  return definition?.kind === "page" && definition.shell === "learner";
}

function splitSuffix(path: string): { pathname: string; suffix: string } {
  const suffixIndex = path.search(/[?#]/);
  return suffixIndex < 0
    ? { pathname: path, suffix: "" }
    : { pathname: path.slice(0, suffixIndex), suffix: path.slice(suffixIndex) };
}

export function canonicalPath(path: string): AppPath {
  const { pathname, suffix } = splitSuffix(path);
  for (const locale of locales) {
    if (locale === defaultLocale) continue;
    const prefix = `/${locale}`;
    if (pathname === prefix) return asAppPath(`/${suffix}`);
    if (pathname.startsWith(`${prefix}/`)) {
      return asAppPath(`${pathname.slice(prefix.length)}${suffix}`);
    }
  }
  return asAppPath(`${pathname}${suffix}`);
}

export function localizedPath(locale: Locale, path: AppPath): AppPath {
  const canonical = canonicalPath(path);
  if (locale === defaultLocale) return canonical;

  const { pathname, suffix } = splitSuffix(canonical);
  return asAppPath(pathname === "/" ? `/${locale}/${suffix}` : `/${locale}${pathname}${suffix}`);
}

export type CourseRouteTarget =
  | { route: "course"; courseRouteKey: CourseRouteKey }
  | { route: "coursePage"; courseRouteKey: CourseRouteKey; page: CoursePageName }
  | { route: "courseWeek"; courseRouteKey: CourseRouteKey; week: string }
  | {
      route: "courseWeekContent";
      content: string;
      courseRouteKey: CourseRouteKey;
      week: string;
    };

export function courseRouteTargetPath(target: CourseRouteTarget): AppPath {
  switch (target.route) {
    case "course":
      return routes.course.path(target);
    case "coursePage":
      return target.page === "announcements"
        ? routes.courseAnnouncements.path(target)
        : routes.courseMaterials.path(target);
    case "courseWeek":
      return routes.courseWeek.path(target);
    case "courseWeekContent":
      return routes.courseWeekContent.path(target);
  }
}
