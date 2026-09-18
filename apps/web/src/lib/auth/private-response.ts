import { markPrivateNoStore } from "../http/response-cache";
import type { RouteCacheProfile } from "../routes";

interface RouteResponsePolicy {
  readonly cache: RouteCacheProfile;
}

export function routeRequiresPrivateResponse(route: RouteResponsePolicy): boolean {
  return route.cache === "privateNoStore";
}

export function applyRouteResponseCachePolicy(
  route: RouteResponsePolicy,
  response: Response,
): Response {
  return routeRequiresPrivateResponse(route) ? markPrivateNoStore(response) : response;
}
