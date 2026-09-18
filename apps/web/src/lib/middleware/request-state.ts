import type { APIContext } from "astro";
import type { RequestTrace } from "../observability/request-tracing";
import type { AppRouteResolution } from "../routes";
import type { createServerSupabaseClient } from "../supabase/server";

type ServerSupabaseClient = ReturnType<typeof createServerSupabaseClient>;

export type Viewer =
  | { readonly kind: "anonymous" }
  | { readonly kind: "authenticated"; readonly userId: string };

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
  readonly route: AppRouteResolution;
  trace: PipelineTrace;
  viewer: ViewerLoadState;
}

/** Initialize one pipeline pass while carrying only trace identity across Astro rewrites. */
export function initializeRequestPipeline(
  context: APIContext,
  route: AppRouteResolution,
): RequestPipelineState {
  const previousTrace = context.locals.requestPipeline?.trace;
  const trace =
    previousTrace?.kind === "owner" || previousTrace?.kind === "inherited"
      ? ({ kind: "inherited", value: previousTrace.value } as const)
      : ({ kind: "none" } as const);
  const state: RequestPipelineState = {
    route,
    trace,
    viewer: { kind: "pending" },
  };
  context.locals.requestPipeline = state;
  return state;
}

export function requestPipelineState(context: APIContext): RequestPipelineState {
  const state = context.locals.requestPipeline;
  if (!state) throw new Error("Request pipeline state was read before route resolution");
  return state;
}
