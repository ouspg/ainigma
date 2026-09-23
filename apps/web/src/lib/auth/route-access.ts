import type { APIContext } from "astro";
import { defineMiddleware } from "astro:middleware";
import { getLocale } from "../i18n";
import { requestPipelineState, type ViewerLoadState } from "../middleware/request-state";
import { routes, type AppPageRouteMatch } from "../routes";
import { createServerSupabaseClient } from "../supabase/server";
import { getCourseAccessState, listCourseAccessRequests } from "./course-access";
import { loadStudentProfile } from "./profile";
import {
  loadCourseCatalogForRequest,
  requestHasSupabaseAuthCookie,
} from "./public-course-catalog-cache";
import { loadLearningSnapshot } from "../learning/repository";
import { safeNextPath, signInPath } from "./redirects";
import { loadVerifiedUserId } from "./viewer";
import { isSessionInvalidatingError } from "./session-errors";
import { findOfferingForRouteKey } from "../learning/identifiers";

type LoadedViewer = Extract<ViewerLoadState, { kind: "loaded" }>;
type PublicRouteContextLoader = (
  context: APIContext,
  route: AppPageRouteMatch,
) => Promise<Response | null> | Response | null;
type ViewerRouteContextLoader = (
  context: APIContext,
  route: AppPageRouteMatch,
  viewer: LoadedViewer,
) => Promise<Response | null> | Response | null;
type RouteContextController =
  | { readonly needsViewer: false; readonly load: PublicRouteContextLoader }
  | { readonly needsViewer: true; readonly load: ViewerRouteContextLoader };

function rewriteToStatus(context: APIContext, status: 404 | 503): Promise<Response> {
  return context.rewrite(new URL(routes.status.path({ code: String(status) }), context.url));
}

async function invalidateSessionAndRedirect(
  context: APIContext,
  supabase: ReturnType<typeof createServerSupabaseClient>,
  event: string,
): Promise<Response> {
  const { error } = await supabase.auth.signOut({ scope: "local" });
  if (error) {
    console.error("[ainigma supabase]", {
      event: `${event}.sign_out_error`,
      trace_id: context.locals.traceId,
      error,
    });
    return rewriteToStatus(context, 503);
  }

  return context.redirect(
    signInPath(getLocale(context.currentLocale), new URL(context.request.url), "session_invalid"),
  );
}

async function loadOrServiceUnavailable<T>(
  context: APIContext,
  event: string,
  loader: () => Promise<T>,
): Promise<{ value: T } | { response: Response }> {
  try {
    return { value: await loader() };
  } catch (error) {
    if (isSessionInvalidatingError(error)) {
      console.warn("[ainigma supabase]", {
        event: "supabase.session.invalidated",
        trace_id: context.locals.traceId,
      });
      return {
        response: await invalidateSessionAndRedirect(
          context,
          createServerSupabaseClient(context),
          "supabase.session.invalidated",
        ),
      };
    }

    console.error("[ainigma supabase]", {
      event,
      trace_id: context.locals.traceId,
      error,
    });
    return { response: await rewriteToStatus(context, 503) };
  }
}

function loadedViewer(viewer: ViewerLoadState): LoadedViewer {
  if (viewer.kind !== "loaded") {
    throw new Error("A route context controller ran before its required viewer was loaded");
  }
  return viewer;
}

function viewerUserId(viewer: LoadedViewer): string | undefined {
  return viewer.viewer.kind === "authenticated" ? viewer.viewer.userId : undefined;
}

async function loadHomeContext(
  context: APIContext,
  _route: AppPageRouteMatch,
  viewer: LoadedViewer,
): Promise<Response | null> {
  const routeViewer = viewer.viewer;
  const userId = viewerUserId(viewer);
  const catalog = await loadOrServiceUnavailable(
    context,
    "supabase.rpc.list_available_courses.public_home.error",
    () => loadCourseCatalogForRequest(viewer.supabase, context.request, userId),
  );
  if ("response" in catalog) return catalog.response;

  if (routeViewer.kind === "anonymous") {
    context.locals.routeContext = {
      kind: "home",
      viewer: routeViewer,
      offerings: catalog.value,
    };
    return null;
  }
  const profile = await loadOrServiceUnavailable(
    context,
    "supabase.rpc.get_my_profile.public_home.error",
    () => loadStudentProfile(viewer.supabase),
  );
  if ("response" in profile) return profile.response;
  context.locals.routeContext = {
    kind: "home",
    viewer: routeViewer,
    profile: profile.value,
    offerings: catalog.value,
  };
  return null;
}

function loadGuestContext(
  context: APIContext,
  _route: AppPageRouteMatch,
  viewerState: LoadedViewer,
): Response | null {
  const viewer = viewerState.viewer;
  if (viewer.kind === "authenticated") {
    return context.redirect(safeNextPath(new URL(context.request.url).searchParams.get("next")));
  }
  context.locals.routeContext = { kind: "public" };
  return null;
}

async function loadLearnerContext(
  context: APIContext,
  _route: AppPageRouteMatch,
  viewer: LoadedViewer,
): Promise<Response | null> {
  if (viewer.viewer.kind === "anonymous") {
    return context.redirect(
      signInPath(getLocale(context.currentLocale), new URL(context.request.url)),
    );
  }
  const userId = viewer.viewer.userId;

  const accountData = await loadOrServiceUnavailable(
    context,
    "supabase.rpc.get_my_profile.error",
    () =>
      Promise.all([
        loadStudentProfile(viewer.supabase),
        loadCourseCatalogForRequest(viewer.supabase, context.request, userId),
        loadLearningSnapshot(viewer.supabase),
      ]),
  );
  if ("response" in accountData) return accountData.response;
  const [profile, availableOfferings, learning] = accountData.value;
  context.locals.routeContext = {
    kind: "learner",
    viewer: viewer.viewer,
    profile,
    learning,
    offerings: availableOfferings,
  };
  return null;
}

async function loadPublicCourseContext(
  context: APIContext,
  route: AppPageRouteMatch,
  viewer: LoadedViewer,
): Promise<Response | null> {
  if (route.profile !== "publicCourse") {
    throw new Error("The public-course controller received a different route profile");
  }
  const userId = viewerUserId(viewer);
  const catalog = await loadOrServiceUnavailable(
    context,
    "supabase.rpc.list_available_courses.error",
    () => loadCourseCatalogForRequest(viewer.supabase, context.request, userId),
  );
  if ("response" in catalog) return catalog.response;

  const availableOffering = findOfferingForRouteKey(catalog.value, route.params.courseRouteKey);
  if (!availableOffering) return rewriteToStatus(context, 404);

  if (viewer.viewer.kind === "anonymous") {
    context.locals.routeContext = {
      kind: "course",
      viewer: viewer.viewer,
      accessState: "anonymous",
      offering: availableOffering,
      offerings: catalog.value,
    };
    return null;
  }

  const courseAccess = await loadOrServiceUnavailable(
    context,
    "supabase.rpc.course_access_state.error",
    () =>
      Promise.all([
        loadStudentProfile(viewer.supabase),
        listCourseAccessRequests(viewer.supabase),
        loadLearningSnapshot(viewer.supabase),
      ]),
  );
  if ("response" in courseAccess) return courseAccess.response;
  const [profile, accessRequests, learning] = courseAccess.value;
  context.locals.routeContext = {
    kind: "course",
    viewer: viewer.viewer,
    accessState: getCourseAccessState(
      learning.courseOfferings,
      accessRequests,
      availableOffering.offeringKey,
    ),
    profile,
    learning,
    offering: availableOffering,
    offerings: catalog.value,
  };
  return null;
}

const loadPublicContext: PublicRouteContextLoader = (context) => {
  context.locals.routeContext = { kind: "public" };
  return null;
};

/** One exhaustive policy-to-controller map; route pathnames do not appear in access logic. */
const routeContextControllers = {
  staticPublic: { needsViewer: false, load: loadPublicContext },
  accountAwareHome: { needsViewer: true, load: loadHomeContext },
  guestOnly: { needsViewer: true, load: loadGuestContext },
  authenticatedLearner: { needsViewer: true, load: loadLearnerContext },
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

  const supabase = createServerSupabaseClient(context);
  if (!requestHasSupabaseAuthCookie(context.request)) {
    state.viewer = {
      kind: "loaded",
      supabase,
      viewer: { kind: "anonymous" },
    };
    return next();
  }

  let userId: string | null;
  try {
    userId = await loadVerifiedUserId(supabase);
  } catch (error) {
    console.error("[ainigma supabase]", {
      event: "supabase.auth.verify.error",
      trace_id: context.locals.traceId,
      error,
    });
    return rewriteToStatus(context, 503);
  }

  if (userId === null) {
    return invalidateSessionAndRedirect(context, supabase, "supabase.auth.invalid_session");
  }

  state.viewer = {
    kind: "loaded",
    supabase,
    viewer: { kind: "authenticated", userId },
  };
  return next();
});

export const loadRouteContext = defineMiddleware(async (context, next) => {
  const state = requestPipelineState(context);
  const route = matchedPage(context);
  if (!route) return next();

  const controller = routeContextControllers[route.profile];
  const response = controller.needsViewer
    ? await controller.load(context, route, loadedViewer(state.viewer))
    : await controller.load(context, route);
  if (!response && !context.locals.routeContext) {
    throw new Error(`Route context controller ${route.profile} returned no context`);
  }
  return response ?? next();
});
