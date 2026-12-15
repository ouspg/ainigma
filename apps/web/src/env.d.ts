/// <reference types="astro/client" />

import type { RequestPipelineState, RouteContext } from "./lib/middleware/request-state";

declare global {
  interface ImportMetaEnv {
    readonly AINIGMA_BUILD_FINNISH?: boolean;
  }

  namespace App {
    interface Locals {
      requestPipeline?: RequestPipelineState;
      routeContext?: RouteContext;
      traceId?: string;
    }
  }
}

export {};
