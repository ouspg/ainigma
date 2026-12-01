import type { AstroRoutePattern, AstroRouteParams, EndpointMethod, RouteContract } from "./policy";
import { routes } from "./registry";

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

export function routePatternUsesParticipantShell(routePattern: string): boolean {
  const definition = routeByPattern.get(routePattern)?.definition;
  return definition?.kind === "page" && definition.shell === "participant";
}
