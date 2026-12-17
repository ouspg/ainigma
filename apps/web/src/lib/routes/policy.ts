/** The route policy vocabulary: every pattern gets one cache, shell, and auth profile. */
export type AppPath = `/${string}`;
export type AstroRoutePattern = `/${string}`;
export type RouteCacheProfile = "public" | "privateNoStore";
export type RouteShellProfile = "none" | "participant";
export type PageRouteProfile =
  | "staticPublic"
  | "accountAwareHome"
  | "guestOnly"
  | "authenticatedParticipant"
  | "authenticatedStaff"
  | "publicCourse"
  | "errorPage";
export type EndpointRouteProfile =
  | "authProtocol"
  | "authenticated"
  | "courseMember"
  | "publicCourseAsset";
export type RouteProfile = PageRouteProfile | EndpointRouteProfile;
export type EndpointMethod = "GET" | "POST";
export type EndpointAuthPolicy = "public" | "authenticated" | "courseMember";
export type EndpointBodyPolicy = "none" | "json" | "form" | "formOrJson";
export type AstroRouteParams = Readonly<Record<string, string | undefined>>;

const profilePolicies = {
  staticPublic: { cache: "public", shell: "none" },
  accountAwareHome: { cache: "privateNoStore", shell: "none" },
  guestOnly: { cache: "privateNoStore", shell: "none" },
  authProtocol: { cache: "privateNoStore", shell: "none", authPolicy: "public" },
  authenticated: { cache: "privateNoStore", shell: "none", authPolicy: "authenticated" },
  authenticatedParticipant: { cache: "privateNoStore", shell: "participant" },
  authenticatedStaff: { cache: "privateNoStore", shell: "none" },
  publicCourse: { cache: "privateNoStore", shell: "participant" },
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

export type RoutePolicy<Profile extends RouteProfile = RouteProfile> = Profile extends RouteProfile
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

export type RouteContract =
  | (RouteContractBase & RoutePolicy<PageRouteProfile> & { readonly kind: "page" })
  | (RouteContractBase & {
      readonly kind: "endpoint";
      readonly methods: EndpointMethods;
    });

export function routePolicy<const Profile extends RouteProfile>(
  profile: Profile,
): RoutePolicy<Profile> {
  return { profile, ...profilePolicies[profile] } as RoutePolicy<Profile>;
}

export function endpointPolicy<
  const Profile extends EndpointRouteProfile,
  const Body extends EndpointBodyPolicy,
>(profile: Profile, bodyPolicy: Body) {
  return { ...routePolicy(profile), bodyPolicy };
}

export function defineRoute<const Contract extends RouteContract, PathArguments extends unknown[]>(
  contract: Contract & { readonly path: (...arguments_: PathArguments) => AppPath },
): Contract & { readonly path: (...arguments_: PathArguments) => AppPath } {
  return contract;
}

export function asAppPath(value: string): AppPath {
  if (!value.startsWith("/") || value.startsWith("//")) {
    throw new Error(`Invalid application path: ${value}`);
  }
  return value as AppPath;
}
