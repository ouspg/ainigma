import { sequence } from "astro:middleware";
import { loadRouteContext, loadViewer } from "./lib/auth/route-access";
import { applyResponsePolicy, resolveRoute, traceRequest } from "./lib/middleware/route-policy";

export const onRequest = sequence(
  resolveRoute,
  traceRequest,
  applyResponsePolicy,
  loadViewer,
  loadRouteContext,
);
