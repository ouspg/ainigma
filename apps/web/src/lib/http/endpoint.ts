import type { APIContext } from "astro";
import { isProfileProvisioningError } from "../auth/session-errors";
import { requestPipelineState, type EndpointRequest } from "../middleware/request-state";
import { logOperationError } from "../observability/request-tracing";
import type { AppEndpointRouteMatch, AppPath } from "../routes";
import { rpcError } from "../supabase/rpc-error";

export function jsonResponse(body: Readonly<Record<string, unknown>>, status = 200): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { "Content-Type": "application/json; charset=utf-8" },
  });
}

export function requestMediaType(request: Request): string | undefined {
  return request.headers.get("Content-Type")?.split(";", 1)[0]?.trim().toLowerCase();
}

/** Return a same-origin form destination without permitting an open redirect. */
export function sameOriginFormDestination(request: Request, fallback: AppPath): string | null {
  const referer = request.headers.get("Referer");
  try {
    const destination = referer ? new URL(referer) : new URL(fallback, request.url);
    return destination.origin === new URL(request.url).origin
      ? destination.pathname + destination.search
      : null;
  } catch {
    return null;
  }
}

/** Middleware has validated the selected route and enforced every declared policy. */
export function requireEndpointRequest<Id extends AppEndpointRouteMatch["id"]>(
  context: Pick<APIContext, "locals">,
  id: Id,
): Extract<EndpointRequest, { readonly id: Id }> {
  const endpoint = requestPipelineState(context).endpoint;
  if (endpoint?.id !== id) throw new Error(`Expected enforced endpoint context for ${id}`);
  return endpoint as Extract<EndpointRequest, { readonly id: Id }>;
}

type RpcErrorStatus = 400 | 401 | 403 | 404 | 409 | 429 | 503;

const rpcErrorStatuses = new Map<string, RpcErrorStatus>([
  ["PT400", 400],
  ["PT401", 401],
  ["PT403", 403],
  ["PT404", 404],
  ["PT409", 409],
  ["PT429", 429],
]);

export function mapRpcError(
  error: unknown,
  context: Pick<APIContext, "locals">,
  unavailable = "service_unavailable",
): Response {
  const failure = rpcError(error);
  const status =
    failure && !isProfileProvisioningError(error)
      ? (rpcErrorStatuses.get(failure.code) ?? 503)
      : 503;
  if (status === 503) logOperationError(context, "supabase.rpc.unavailable", error);
  if (status === 429) {
    console.warn("[ainigma supabase]", {
      event: "supabase.rpc.rate_limited",
      trace_id: context.locals.traceId,
      rpc_code: failure?.code,
    });
  }
  return jsonResponse({ error: failure && status !== 503 ? failure.message : unavailable }, status);
}
