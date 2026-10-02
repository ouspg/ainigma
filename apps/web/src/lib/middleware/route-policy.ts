import type { APIContext } from "astro";
import { defineMiddleware } from "astro:middleware";
import { applyRouteResponseCachePolicy, markPrivateNoStore } from "../http/response-cache";
import { jsonResponse } from "../http/endpoint";
import { courseAssetErrorResponse } from "../learning/course-assets";
import {
  addTraceHeaders,
  logRequestComplete,
  logRequestError,
  logRequestStart,
  startRequestTrace,
} from "../observability/request-tracing";
import { resolveAppRoute, routes, type AppRouteResolution } from "../routes";
import {
  initializeRequestPipeline,
  requestPipelineState,
  type RequestPipelineState,
} from "./request-state";
import { applySupabaseResponseHeaders } from "../supabase/response-headers";

function routeTraceName(resolution: AppRouteResolution): string {
  switch (resolution.status) {
    case "matched":
    case "invalidParams":
      return resolution.route.id;
    case "methodNotAllowed":
      return resolution.id;
    case "internal":
      return resolution.pattern;
    case "unregistered":
      return "unregistered";
  }
}

function rewriteToNotFound(context: APIContext) {
  return context.rewrite(new URL(routes.status.path({ code: "404" }), context.url));
}

function finalizeResponse(state: RequestPipelineState, response: Response): Response {
  const { route } = state;
  const cacheControlled =
    route.status === "matched" || route.status === "invalidParams"
      ? applyRouteResponseCachePolicy(route.route.cache, response)
      : route.status === "methodNotAllowed" || route.status === "unregistered"
        ? markPrivateNoStore(response)
        : response;
  const withSupabaseHeaders = applySupabaseResponseHeaders(
    cacheControlled,
    state.supabaseResponseHeaders,
  );

  return state.trace.kind === "owner"
    ? addTraceHeaders(withSupabaseHeaders, state.trace.value)
    : withSupabaseHeaders;
}

export const resolveRoute = defineMiddleware((context, next) => {
  initializeRequestPipeline(
    context,
    resolveAppRoute(context.routePattern, context.params, context.request.method),
  );
  return next();
});

export const traceRequest = defineMiddleware(async (context, next) => {
  const state = requestPipelineState(context);
  if (context.isPrerendered || state.trace.kind !== "none") return next();

  const route = routeTraceName(state.route);
  const trace = startRequestTrace(context.request);
  state.trace = { kind: "owner", value: trace };
  context.locals.traceId = trace.traceId;
  logRequestStart(context, trace, route);

  try {
    const response = await next();
    logRequestComplete(context, trace, route, response.status);
    return response;
  } catch (error) {
    logRequestError(context, trace, route, error);
    throw error;
  }
});

export const applyResponsePolicy = defineMiddleware(async (context, next) => {
  // Capture this pass: a nested context.rewrite() initializes a separate pass in the same locals.
  const state = requestPipelineState(context);
  const { route } = state;
  let response: Response;

  switch (route.status) {
    case "internal":
      response = await next();
      break;
    case "unregistered":
      console.error("[ainigma routing]", {
        event: "route.unregistered",
        route_pattern: route.pattern,
        trace_id: context.locals.traceId,
      });
      response = new Response("Internal Server Error", { status: 500 });
      break;
    case "methodNotAllowed":
      response = new Response("Method Not Allowed", {
        status: 405,
        headers: { Allow: route.allowedMethods.join(", ") },
      });
      break;
    case "invalidParams":
      response =
        route.route.kind === "page"
          ? await rewriteToNotFound(context)
          : route.route.profile === "publicCourseAsset"
            ? courseAssetErrorResponse(404)
            : jsonResponse({ error: "course_not_found" }, 404);
      break;
    case "matched":
      response = await next();
      if (
        response.status === 404 &&
        route.route.kind === "page" &&
        route.route.profile !== "errorPage" &&
        requestPipelineState(context) === state
      ) {
        response = await rewriteToNotFound(context);
      }
      break;
  }

  return finalizeResponse(state, response);
});
