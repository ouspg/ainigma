import { sequence } from "astro:middleware";
import { loadRouteContext, loadViewer } from "./lib/middleware/page-context";
import { applyResponsePolicy, resolveRoute, traceRequest } from "./lib/middleware/route-policy";
import { enforceEndpointAccess } from "./lib/middleware/endpoint-access";

export const onRequest = sequence(
  resolveRoute,
  traceRequest,
  applyResponsePolicy,
  enforceEndpointAccess,
  loadViewer,
  loadRouteContext,
);
