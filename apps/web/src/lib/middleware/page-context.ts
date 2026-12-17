import type { APIContext } from "astro";
import { defineMiddleware } from "astro:middleware";
import { getLocale } from "../i18n";
import { loadCourseAccessState } from "../learning/course-access";
import { findOfferingForRouteKey } from "../learning/identifiers";
import { loadStudentProfile } from "../learning/profile";
import { loadCourseCatalogForRequest } from "../learning/course-catalog-cache";
import { loadLearningSnapshot } from "../learning/repository";
import { safeNextPath, signInPath } from "../auth/redirects";
import { loadVerifiedUserId, requestHasSupabaseAuthCookie } from "../auth/viewer";
import { isSessionInvalidatingError } from "../auth/session-errors";
import { logEvent, logOperationError } from "../observability/log";
import { routes, type AppPageRouteMatch } from "../routes";
import { getServerSupabaseClient } from "../supabase/server";
import { loadStaffOfferings } from "../teaching-staff/data";
import { requestPipelineState, type ViewerLoadState } from "./request-state";

type LoadedViewer = Extract<ViewerLoadState, { kind: "loaded" }>;
type RouteContextController =
  | { readonly needsViewer: false; readonly load: (context: APIContext) => null }
  | {
      readonly needsViewer: true;
      readonly load: (
        context: APIContext,
        route: AppPageRouteMatch,
        viewer: LoadedViewer,
      ) => Promise<Response | null> | Response | null;
    };

function rewriteToStatus(
  context: Pick<APIContext, "rewrite" | "url">,
  status: 404 | 503,
): Promise<Response> {
  return context.rewrite(new URL(routes.status.path({ status }), context.url));
}

export async function invalidateSessionAndRedirect(
  context: Pick<
    APIContext,
    "cookies" | "currentLocale" | "locals" | "redirect" | "request" | "rewrite" | "url"
  >,
): Promise<Response> {
  logEvent(context, "warn", "supabase.session.invalidated");
  const { error } = await getServerSupabaseClient(context).auth.signOut({ scope: "local" });
  if (error) {
    logOperationError(context, "supabase.session.sign_out.error", error);
    return rewriteToStatus(context, 503);
  }
  return context.redirect(
    signInPath(getLocale(context.currentLocale), context.url, "sessionInvalidated"),
  );
}

function loadedViewer(state: ViewerLoadState): LoadedViewer {
  if (state.kind !== "loaded")
    throw new Error("A page controller ran before its viewer was loaded");
  return state;
}

function viewerUserId(viewer: LoadedViewer): string | undefined {
  return viewer.viewer.kind === "authenticated" ? viewer.viewer.userId : undefined;
}

async function loadHomeContext(
  context: APIContext,
  _route: AppPageRouteMatch,
  viewer: LoadedViewer,
): Promise<null> {
  const catalog = loadCourseCatalogForRequest(
    viewer.supabase,
    context.request,
    viewerUserId(viewer),
  );
  if (viewer.viewer.kind === "anonymous") {
    context.locals.routeContext = { kind: "home", viewer: viewer.viewer, offerings: await catalog };
    return null;
  }
  const [offerings, profile] = await Promise.all([catalog, loadStudentProfile(viewer.supabase)]);
  context.locals.routeContext = { kind: "home", viewer: viewer.viewer, offerings, profile };
  return null;
}

function loadGuestContext(
  context: APIContext,
  _route: AppPageRouteMatch,
  viewer: LoadedViewer,
): Response | null {
  if (viewer.viewer.kind === "authenticated")
    return context.redirect(safeNextPath(context.url.searchParams.get("next")));
  context.locals.routeContext = { kind: "public" };
  return null;
}

async function loadParticipantContext(
  context: APIContext,
  _route: AppPageRouteMatch,
  viewer: LoadedViewer,
): Promise<Response | null> {
  if (viewer.viewer.kind === "anonymous")
    return context.redirect(signInPath(getLocale(context.currentLocale), context.url));
  const [profile, offerings, learning] = await Promise.all([
    loadStudentProfile(viewer.supabase),
    loadCourseCatalogForRequest(viewer.supabase, context.request, viewer.viewer.userId),
    loadLearningSnapshot(viewer.supabase),
  ]);
  context.locals.routeContext = {
    kind: "participant",
    viewer: viewer.viewer,
    profile,
    offerings,
    learning,
  };
  return null;
}

async function loadTeachingStaffContext(
  context: APIContext,
  _route: AppPageRouteMatch,
  viewer: LoadedViewer,
): Promise<Response | null> {
  if (viewer.viewer.kind === "anonymous")
    return context.redirect(signInPath(getLocale(context.currentLocale), context.url));
  const offerings = await loadStaffOfferings(viewer.supabase);
  if (!offerings.length) return rewriteToStatus(context, 404);
  const profile = await loadStudentProfile(viewer.supabase);
  context.locals.routeContext = { kind: "teachingStaff", profile, offerings };
  return null;
}

async function loadPublicCourseContext(
  context: APIContext,
  route: AppPageRouteMatch,
  viewer: LoadedViewer,
): Promise<Response | null> {
  if (route.profile !== "publicCourse")
    throw new Error("The course controller received a different page policy");
  const offerings = await loadCourseCatalogForRequest(
    viewer.supabase,
    context.request,
    viewerUserId(viewer),
  );
  const offering = findOfferingForRouteKey(offerings, route.params.courseRouteKey);
  if (!offering) return rewriteToStatus(context, 404);
  if (viewer.viewer.kind === "anonymous") {
    context.locals.routeContext = {
      kind: "course",
      viewer: viewer.viewer,
      accessState: "anonymous",
      offering,
      offerings,
    };
    return null;
  }
  const [profile, accessState, learning] = await Promise.all([
    loadStudentProfile(viewer.supabase),
    loadCourseAccessState(viewer.supabase, route.params.courseRouteKey),
    loadLearningSnapshot(viewer.supabase),
  ]);
  context.locals.routeContext = {
    kind: "course",
    viewer: viewer.viewer,
    offering,
    offerings,
    profile,
    learning,
    accessState,
  };
  return null;
}

const loadPublicContext = (context: APIContext): null => {
  context.locals.routeContext = { kind: "public" };
  return null;
};

/** One exhaustive policy-to-controller map; request pathnames do not authorize access. */
const routeContextControllers = {
  staticPublic: { needsViewer: false, load: loadPublicContext },
  accountAwareHome: { needsViewer: true, load: loadHomeContext },
  guestOnly: { needsViewer: true, load: loadGuestContext },
  authenticatedParticipant: { needsViewer: true, load: loadParticipantContext },
  authenticatedStaff: { needsViewer: true, load: loadTeachingStaffContext },
  publicCourse: { needsViewer: true, load: loadPublicCourseContext },
  errorPage: { needsViewer: false, load: loadPublicContext },
} as const satisfies Record<AppPageRouteMatch["profile"], RouteContextController>;

function matchedPage(context: APIContext): AppPageRouteMatch | null {
  const { route } = requestPipelineState(context);
  return route.status === "matched" && route.route.kind === "page" ? route.route : null;
}

export const loadViewer = defineMiddleware(async (context, next) => {
  const state = requestPipelineState(context);
  const route = matchedPage(context);
  if (!route || !routeContextControllers[route.profile].needsViewer) {
    state.viewer = { kind: "notRequired" };
    return next();
  }
  const supabase = getServerSupabaseClient(context);
  let userId: string | null = null;
  if (requestHasSupabaseAuthCookie(context.request)) {
    try {
      userId = await loadVerifiedUserId(supabase);
    } catch (error) {
      logOperationError(context, "supabase.auth.verify.error", error);
      return rewriteToStatus(context, 503);
    }
    if (userId === null) return invalidateSessionAndRedirect(context);
  }
  state.viewer = {
    kind: "loaded",
    supabase,
    viewer: userId === null ? { kind: "anonymous" } : { kind: "authenticated", userId },
  };
  return next();
});

export const loadRouteContext = defineMiddleware(async (context, next) => {
  const state = requestPipelineState(context);
  const route = matchedPage(context);
  if (!route) return next();
  const controller = routeContextControllers[route.profile];
  const pending = controller.needsViewer
    ? controller.load(context, route, loadedViewer(state.viewer))
    : controller.load(context);
  let response: Response | null;
  try {
    response = await pending;
  } catch (error) {
    if (isSessionInvalidatingError(error)) return invalidateSessionAndRedirect(context);
    logOperationError(context, `supabase.page_context.${route.id}.error`, error);
    return rewriteToStatus(context, 503);
  }
  if (!response && !context.locals.routeContext)
    throw new Error(`Page controller ${route.profile} returned no context`);
  return response ?? next();
});
