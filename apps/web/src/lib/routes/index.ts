/**
 * The application route registry. Astro remains the router; `registry.ts` assigns one typed
 * security and response policy to each pattern it selects, and is the file to edit when a
 * route is added. `policy.ts` holds the policy vocabulary, `resolve.ts` matches a selected
 * pattern to its policy, and `paths.ts` builds localized links.
 */
export type { CoursePageName } from "../learning/course-grammar";
export type {
  AppPath,
  AstroRouteParams,
  AstroRoutePattern,
  EndpointAuthPolicy,
  EndpointBodyPolicy,
  EndpointMethod,
  RouteCacheProfile,
  RouteProfile,
  RouteShellProfile,
} from "./policy";
export {
  courseWeekContentSubpath,
  parseCourseWeekContentSubpath,
  routes,
  type CourseWeekContentLocation,
  type ErrorStatus,
} from "./registry";
export {
  resolveAppRoute,
  routePatternUsesParticipantShell,
  type AppEndpointRouteMatch,
  type AppPageRouteMatch,
  type AppRouteMatch,
  type AppRoutePolicyMatch,
  type AppRouteResolution,
  type RouteId,
} from "./resolve";
export {
  canonicalPath,
  courseRouteTargetPath,
  localizedPath,
  type CourseRouteTarget,
} from "./paths";
