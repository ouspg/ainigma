/// <reference types="astro/client" />

import type { RequestPipelineState, RouteContext } from "./lib/middleware/request-state";

declare global {
  namespace App {
    interface Locals {
      requestPipeline?: RequestPipelineState;
      routeContext?: RouteContext;
      traceId?: string;
    }
  }
}

export {};
