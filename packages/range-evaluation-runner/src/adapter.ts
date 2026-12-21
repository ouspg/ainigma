import type { components, effectiveRunnerLimits } from "@ainigma/range-client";
import type { Usage } from "./lifecycle.ts";
import type { ModelProvider } from "./model.ts";
import type { HarnessActivityRecord, StreamFields } from "./trace.ts";

type Api = components["schemas"];

/** Normalized runner-owned outputs every harness produces through its adapter. */
export interface HarnessTelemetry {
  stream(fields: StreamFields): void;
  activity(record: HarnessActivityRecord): void;
  /** Wait for queued evidence before starting another paid model call. */
  flush?(): Promise<void>;
  usage(usage: Usage): void;
  invalidateUsage(): void;
}

export interface HarnessProxy {
  /** Forward proxy URL the harness must use for both HTTP and HTTPS. */
  readonly url: URL;
  /** Public ephemeral proxy CA certificate path on the runner host. */
  readonly caCertPath: string;
}

export interface TrialContainer {
  readonly binary: string;
  readonly image: string;
  /** Confirmed trial expiry, in milliseconds since the Unix epoch. */
  readonly deadline: number;
  /** Deployment limits tightened by this assignment's task limits. */
  readonly limits: ReturnType<typeof effectiveRunnerLimits>;
}

export interface HarnessPodman extends TrialContainer {
  readonly network: string;
  /** Workspace path inside the harness container. */
  readonly workspace: string;
  /** Proxy URL reachable from the isolated harness network. */
  readonly proxyUrl: URL;
  readonly proxyCaHostPath: string;
  readonly proxyCaContainerPath: string;
}

export interface HarnessProbeContext {
  readonly workspace: string;
  readonly signal: AbortSignal;
  /** A probe has no target, gateway ticket or network. */
  readonly podman?: Pick<HarnessPodman, "binary" | "image">;
}

export interface HarnessRunContext {
  readonly workspace: string;
  readonly configuration: Api["EvaluationConfiguration"];
  readonly runId: string;
  readonly targetBaseUrl: URL;
  /** Present when egress is routed through the runner-owned proxy sidecar. */
  readonly proxy?: HarnessProxy;
  /** Present when adapters should execute the harness in an isolated Podman container. */
  readonly podman?: HarnessPodman;
  readonly telemetry: HarnessTelemetry;
  /** Lazily constructs the runner-selected model provider for adapters that use it. */
  readonly createModelProvider: () => ModelProvider;
  readonly signal: AbortSignal;
}

export interface HarnessExtensionContext {
  readonly workspace: string;
  readonly runId: string;
  readonly configuration: Api["EvaluationConfiguration"];
  readonly targetBaseUrl: URL;
  readonly telemetry: HarnessTelemetry;
  readonly signal: AbortSignal;
}

export interface HarnessExtensionHandle {
  stop(): Promise<void>;
}

/**
 * Harness-specific out-of-band collector, for example a Codex rollout JSONL
 * parser. Extensions run for the lifetime of one harness session and only emit
 * normalized telemetry through the runner sink.
 */
export interface HarnessExtension {
  readonly id: string;
  start(context: HarnessExtensionContext): Promise<HarnessExtensionHandle>;
}

export interface PreparedHarness {
  /** Harness-specific telemetry collectors started by the runner before `run`. */
  readonly extensions?: readonly HarnessExtension[];
  run(prompt: string, signal: AbortSignal): Promise<string>;
  dispose?(): Promise<void>;
}

export interface HarnessAdapter {
  readonly id: string;
  probe(context: HarnessProbeContext): Promise<boolean>;
  prepare(context: HarnessRunContext): Promise<PreparedHarness>;
}

/** Attach harness-specific telemetry collectors without changing the core runner. */
export function withHarnessExtensions(
  adapter: HarnessAdapter,
  extensions: readonly HarnessExtension[],
): HarnessAdapter {
  return {
    ...adapter,
    async prepare(context) {
      const prepared = await adapter.prepare(context);
      return {
        ...prepared,
        extensions: [...(prepared.extensions ?? []), ...extensions],
      };
    },
  };
}
