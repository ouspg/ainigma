import type { APIContext } from "astro";
import type { SupabaseClient } from "@supabase/supabase-js";
import type {
  AvailableCourseOffering,
  CourseAccessState,
  CourseMembership,
} from "../learning/course-access";
import type { StudentProfile } from "../learning/types";
import type { LearningSnapshot } from "../learning/repository";
import type { RequestTrace } from "../observability/request-tracing";
import type { AppEndpointRouteMatch, AppPageRouteMatch, AppRouteResolution } from "../routes";
import type { Database } from "@ainigma/supabase-types/public";
import type { StaffOffering } from "../teaching-staff/data";

type ServerSupabaseClient = SupabaseClient<Database>;

type AuthenticatedEndpointRequest = Exclude<AppEndpointRouteMatch, { authPolicy: "public" }> & {
  readonly supabase: ServerSupabaseClient;
  readonly userId: string;
};

export type EndpointRequest =
  | Extract<AppEndpointRouteMatch, { authPolicy: "public" }>
  | Extract<AuthenticatedEndpointRequest, { authPolicy: "authenticated" }>
  | (Extract<AuthenticatedEndpointRequest, { authPolicy: "courseMember" }> & {
      readonly membership: CourseMembership;
    });

export type Viewer =
  | { readonly kind: "anonymous" }
  | { readonly kind: "authenticated"; readonly userId: string };

export type AnonymousViewer = Extract<Viewer, { kind: "anonymous" }>;
export type AuthenticatedViewer = Extract<Viewer, { kind: "authenticated" }>;

export type HomeRouteContext =
  | {
      readonly kind: "home";
      readonly viewer: AnonymousViewer;
      readonly offerings: readonly AvailableCourseOffering[];
    }
  | {
      readonly kind: "home";
      readonly viewer: AuthenticatedViewer;
      readonly profile: StudentProfile;
      readonly offerings: readonly AvailableCourseOffering[];
    };

export interface ParticipantRouteContext {
  readonly kind: "participant";
  readonly viewer: AuthenticatedViewer;
  readonly profile: StudentProfile;
  readonly learning: LearningSnapshot;
  readonly offerings: readonly AvailableCourseOffering[];
}

export type CourseRouteContext =
  | {
      readonly kind: "course";
      readonly viewer: AnonymousViewer;
      readonly accessState: "anonymous";
      readonly offering: AvailableCourseOffering;
      readonly offerings: readonly AvailableCourseOffering[];
    }
  | {
      readonly kind: "course";
      readonly viewer: AuthenticatedViewer;
      readonly accessState: Exclude<CourseAccessState, "anonymous">;
      readonly profile: StudentProfile;
      readonly learning: LearningSnapshot;
      readonly offering: AvailableCourseOffering;
      readonly offerings: readonly AvailableCourseOffering[];
    };

export type RouteContext =
  | { readonly kind: "public" }
  | HomeRouteContext
  | ParticipantRouteContext
  | {
      readonly kind: "teachingStaff";
      readonly profile: StudentProfile;
      readonly offerings: readonly StaffOffering[];
    }
  | CourseRouteContext;

export function requireRouteContext<Kind extends RouteContext["kind"]>(
  context: RouteContext | undefined,
  kind: Kind,
): Extract<RouteContext, { kind: Kind }> {
  if (context?.kind !== kind) {
    throw new Error(`Expected ${kind} route context, received ${context?.kind ?? "none"}`);
  }
  return context as Extract<RouteContext, { kind: Kind }>;
}

export type ViewerLoadState =
  | { readonly kind: "pending" }
  | { readonly kind: "notRequired" }
  | {
      readonly kind: "loaded";
      readonly supabase: ServerSupabaseClient;
      readonly viewer: Viewer;
    };

type PipelineTrace =
  | { readonly kind: "none" }
  | { readonly kind: "owner"; readonly value: RequestTrace }
  | { readonly kind: "inherited"; readonly value: RequestTrace };

export interface RequestPipelineState {
  /** Cache-safety headers emitted by the request-scoped Supabase SSR client. */
  readonly supabaseResponseHeaders: Headers;
  readonly route: AppRouteResolution;
  supabase: ServerSupabaseClient | undefined;
  endpoint: EndpointRequest | undefined;
  trace: PipelineTrace;
  viewer: ViewerLoadState;
}

/** Reset route state while retaining request-owned resources across Astro rewrites. */
export function initializeRequestPipeline(
  context: APIContext,
  route: AppRouteResolution,
): RequestPipelineState {
  const previousState = context.locals.requestPipeline;
  const previousTrace = previousState?.trace;
  const trace =
    previousTrace?.kind === "owner" || previousTrace?.kind === "inherited"
      ? ({ kind: "inherited", value: previousTrace.value } as const)
      : ({ kind: "none" } as const);
  const state: RequestPipelineState = {
    route,
    // A rewrite is another pipeline pass for the same response. Keep pending
    // auth headers until the outermost pass returns the final response.
    supabaseResponseHeaders: previousState?.supabaseResponseHeaders ?? new Headers(),
    supabase: previousState?.supabase,
    endpoint: undefined,
    trace,
    viewer: { kind: "pending" },
  };
  delete context.locals.routeContext;
  context.locals.requestPipeline = state;
  return state;
}

export function requestPipelineState(context: Pick<APIContext, "locals">): RequestPipelineState {
  const state = context.locals.requestPipeline;
  if (!state) throw new Error("Request pipeline state was read before route resolution");
  return state;
}

type PageParams<Id extends AppPageRouteMatch["id"]> = Extract<
  AppPageRouteMatch,
  { readonly id: Id }
>["params"];

/** The registry-parsed parameters of the page route this pipeline pass matched. */
export function requirePageParams<Id extends AppPageRouteMatch["id"]>(
  context: Pick<APIContext, "locals">,
  id: Id,
): PageParams<Id> {
  const { route } = requestPipelineState(context);
  if (route.status === "matched" && route.route.kind === "page" && route.route.id === id) {
    // The id check above selects exactly the match whose params PageParams<Id> names.
    return route.route.params as PageParams<Id>;
  }
  throw new Error(`Expected the matched ${id} page route`);
}
