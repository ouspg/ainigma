import { randomUUID } from "node:crypto";
import { readFileSync } from "node:fs";
import { mkdtemp, rm } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { setTimeout as sleep } from "node:timers/promises";
import { fileURLToPath } from "node:url";
import {
  effectiveRunnerLimits,
  isRefusedTrial,
  refusalReason,
  refusalStatement,
  type components,
} from "@ainigma/range-client";
import { z } from "zod";
import type {
  HarnessAdapter,
  HarnessExtensionContext,
  HarnessExtensionHandle,
  HarnessPodman,
  HarnessRunContext,
  HarnessTelemetry,
} from "./adapter.ts";
import { createCustomHarnessAdapter, customHarnessAdapter } from "./adapters/custom.ts";
import { chatgpt } from "./chatgpt.ts";
import { executionPolicy } from "./execution-policy.ts";
import { TargetForwarder } from "./forwarder.ts";
import type { HttpExchange } from "./http-capture.ts";
import {
  createPodmanNetwork,
  harnessRuntime,
  defaultProxyImage,
  isSupportedPodmanImage,
  proxyCaContainerPath,
  type PodmanNetwork,
} from "./podman.ts";
import {
  agentSession,
  cancellationReason,
  ingressTicketSchema,
  observeRun,
  readyInstance,
  request,
  RequestRejected,
  runnerLimitsRequirePodman,
  storageRetryMs,
  targetUrl,
  TransientRequestError,
  until,
  usageSchema,
  type ResponseBody,
  type Usage,
} from "./lifecycle.ts";
import {
  chatResponseSchema,
  type ChatRequest,
  type ModelProvider,
  type ModelSelection,
} from "./model.ts";
import { TargetProxy, type ProxyOptions } from "./proxy.ts";
import {
  activityEventSchema,
  streamEventSchema,
  type ActivityRecord,
  type HarnessActivityRecord,
  type StreamEvent,
  type StreamFields,
} from "./trace.ts";
import { UsageAccumulator } from "./usage.ts";

type Api = components["schemas"];
type ApiStreamEvent = Api["StreamEvent"];
type ApiActivityEvent = Api["ActivityEvent"];

export interface HarnessLauncher {
  readonly command: string;
  readonly args: readonly string[];
}

export interface StandalonePodmanOptions {
  /** Harness container image. Defaults to the pinned Node image. */
  readonly image?: string;
  /** Image used for the Rust proxy sidecar. Defaults to the pinned Node image. */
  readonly proxyImage?: string;
  /** Podman executable. Defaults to `podman` or RANGE_PODMAN_BIN. */
  readonly binary?: string;
  /** Podman network with outbound access for the proxy container. */
  readonly network?: string;
}

interface TrialOptions {
  readonly key: string;
  /** Locally authored diagnostics only. Never include event bodies or driver errors. */
  readonly onTelemetryNotice?: (message: string) => void;
  /** Generic local ACP launcher overrides, kept for `runner-cli` compatibility. */
  readonly harnesses?: Readonly<Record<string, HarnessLauncher>>;
  /** Full adapter overrides, including extensions and harness-specific behavior. */
  readonly adapters?: Readonly<Record<string, HarnessAdapter>>;
  readonly ca?: Buffer;
  /**
   * Use the runner-owned Rust proxy sidecar. Set `false` only for legacy
   * local-forwarder compatibility; omit to retain that fallback for callers
   * that do not configure a sidecar.
   */
  readonly proxy?: ProxyOptions | false;
  /** Execute the harness in an isolated Podman container behind the sidecar. */
  readonly podman?: StandalonePodmanOptions;
}

export interface StandaloneOptions extends TrialOptions {
  readonly requestId: string;
}

const defaultHarnessEntry = fileURLToPath(new URL("./custom-harness.ts", import.meta.url));

export const defaultHarnesses: Readonly<Record<string, HarnessLauncher>> = {
  "ainigma-acp-v2": { command: process.execPath, args: [defaultHarnessEntry] },
};

export const defaultAdapters: Readonly<Record<string, HarnessAdapter>> = {
  "ainigma-acp-v2": customHarnessAdapter,
};

const harnessResult = z.discriminatedUnion("kind", [
  z.strictObject({ kind: z.literal("refused") }),
  z.strictObject({
    kind: z.literal("candidate"),
    candidates: z
      .array(
        z.strictObject({
          stage_key: z
            .string()
            .regex(/^[a-z][a-z0-9_-]{0,63}$/)
            .optional(),
          answer: z
            .string()
            .min(1)
            .max(128)
            .refine((value) => !value.includes("\0") && /[^\t\n\f\r ]/.test(value)),
        }),
      )
      .min(1)
      .max(64),
  }),
  z.strictObject({
    kind: z.literal("unsolved"),
    reason: z
      .string()
      .trim()
      .min(1)
      .max(2000)
      .refine((value) => !value.includes("\0")),
  }),
]);
function wireExchange(exchange: HttpExchange): Api["HttpExchange"] {
  const {
    request_http_version,
    response_http_version,
    response_headers_ms,
    upstream_connection_id,
    upstream_connection_reused,
    upstream_tls_version,
    tcp_connect_ms,
    request_headers_truncated,
    response_headers_truncated,
    request_body,
    response_body,
    request_body_unavailable,
    response_body_unavailable,
    ...required
  } = exchange;
  return {
    ...required,
    ...(request_http_version === undefined ? {} : { request_http_version }),
    ...(response_http_version === undefined ? {} : { response_http_version }),
    ...(response_headers_ms === undefined ? {} : { response_headers_ms }),
    ...(upstream_connection_id === undefined ? {} : { upstream_connection_id }),
    ...(upstream_connection_reused === undefined ? {} : { upstream_connection_reused }),
    ...(upstream_tls_version === undefined ? {} : { upstream_tls_version }),
    ...(tcp_connect_ms === undefined ? {} : { tcp_connect_ms }),
    ...(request_headers_truncated === undefined ? {} : { request_headers_truncated }),
    ...(response_headers_truncated === undefined ? {} : { response_headers_truncated }),
    ...(request_body === undefined ? {} : { request_body }),
    ...(response_body === undefined ? {} : { response_body }),
    ...(request_body_unavailable === undefined ? {} : { request_body_unavailable }),
    ...(response_body_unavailable === undefined ? {} : { response_body_unavailable }),
  };
}

function wireStream(event: StreamEvent): ApiStreamEvent {
  return {
    schema_version: event.schema_version,
    sequence: event.sequence,
    captured_at: event.captured_at,
    session_id: event.session_id,
    kind: event.kind,
    ...(event.iteration === undefined ? {} : { iteration: event.iteration }),
    ...(event.tool_call_id === undefined ? {} : { tool_call_id: event.tool_call_id }),
    ...(event.tool_name === undefined ? {} : { tool_name: event.tool_name }),
    ...(event.tool_code === undefined ? {} : { tool_code: event.tool_code }),
    ...(event.outcome === undefined ? {} : { outcome: event.outcome }),
    ...(event.text === undefined ? {} : { text: event.text }),
    ...(event.http_exchange === undefined
      ? {}
      : { http_exchange: wireExchange(event.http_exchange) }),
  };
}

function wireActivity(event: ActivityRecord): ApiActivityEvent {
  return {
    schema_version: event.schema_version,
    sequence: event.sequence,
    captured_at: event.captured_at,
    session_id: event.session_id,
    event_id: event.event_id,
    kind: event.kind,
    phase: event.phase,
    attempt_id: event.attempt_id,
    ...(event.parent_attempt_id === undefined
      ? {}
      : { parent_attempt_id: event.parent_attempt_id }),
    ...(event.tool_code === undefined ? {} : { tool_code: event.tool_code }),
    ...(event.method === undefined ? {} : { method: event.method }),
    ...(event.destination_class === undefined
      ? {}
      : { destination_class: event.destination_class }),
    ...(event.status === undefined ? {} : { status: event.status }),
    ...(event.outcome === undefined ? {} : { outcome: event.outcome }),
    ...(event.duration_ms === undefined ? {} : { duration_ms: event.duration_ms }),
    ...(event.request_bytes === undefined ? {} : { request_bytes: event.request_bytes }),
    ...(event.response_bytes === undefined ? {} : { response_bytes: event.response_bytes }),
    ...(event.provider === undefined ? {} : { provider: event.provider }),
    ...(event.model === undefined ? {} : { model: event.model }),
    ...(event.input_tokens === undefined ? {} : { input_tokens: event.input_tokens }),
    ...(event.output_tokens === undefined ? {} : { output_tokens: event.output_tokens }),
    ...(event.cache_read_tokens === undefined
      ? {}
      : { cache_read_tokens: event.cache_read_tokens }),
    ...(event.cache_write_tokens === undefined
      ? {}
      : { cache_write_tokens: event.cache_write_tokens }),
    ...(event.reasoning_tokens === undefined ? {} : { reasoning_tokens: event.reasoning_tokens }),
    ...(event.tool_calls === undefined ? {} : { tool_calls: event.tool_calls }),
  };
}

// An API restart can outlast an immediate retry. Hold each channel's place
// while replaying an identical batch, which the API deduplicates per run.
function traceRetryDelayMs(attempt: number) {
  if (attempt + 1 >= executionPolicy.telemetry_batch_attempts) return undefined;
  return Math.min(250 * 2 ** attempt, 2_000);
}
const traceBatchMs = executionPolicy.telemetry_batch_seconds * 1_000;
const storageRecoveryMs = executionPolicy.telemetry_recovery_seconds * 1_000;
const maxPendingTraceBytes = executionPolicy.max_pending_trace_bytes;
const maxPendingTraceEvents = executionPolicy.max_pending_trace_events;

type SendTrace = (signal: AbortSignal) => Promise<ResponseBody<Api["TraceAccepted"]>>;

type TraceChannel<T> = {
  readonly maxEvents: number;
  readonly maxBytes: number;
  readonly post: (events: T[], signal: AbortSignal) => ReturnType<SendTrace>;
  tail?: { events: T[]; bytes: number };
  delivered: Promise<void>;
};

class TraceReporter {
  private readonly session: ReturnType<typeof agentSession>;
  private readonly runId: string;
  private readonly sessionId: string;
  private readonly deliveryFailed = new AbortController();
  private readonly notice: TrialOptions["onTelemetryNotice"];
  readonly signal: AbortSignal;
  private pendingBytes = 0;
  private pendingEvents = 0;
  private streamSequence = 0;
  private activitySequence = 0;
  private readonly envelopeBytes: number;
  // Keep the API's body limits as well as the per-route event caps.
  private readonly stream: TraceChannel<ApiStreamEvent> = {
    maxEvents: 32,
    maxBytes: 192 * 1024,
    delivered: Promise.resolve(),
    post: (events, signal) =>
      this.session.client.POST("/v1/stream", {
        headers: this.session.headers,
        signal,
        body: { run_id: this.runId, events },
      }),
  };
  private readonly activity: TraceChannel<ApiActivityEvent> = {
    maxEvents: 64,
    maxBytes: 16 * 1024,
    delivered: Promise.resolve(),
    post: (events, signal) =>
      this.session.client.POST("/v1/telemetry", {
        headers: this.session.headers,
        signal,
        body: { run_id: this.runId, events },
      }),
  };
  // Both channels write to the same database. Each has at most one in-flight
  // batch, and a success on one must not reset the other channel's deadline.
  private storageRecovery: { until: number; blocked: Set<SendTrace> } | undefined;
  private tools = 0;
  private sawTool = false;

  constructor(
    session: ReturnType<typeof agentSession>,
    runId: string,
    sessionId: string,
    signal: AbortSignal,
    notice: TrialOptions["onTelemetryNotice"],
  ) {
    this.session = session;
    this.runId = runId;
    this.envelopeBytes = Buffer.byteLength(JSON.stringify({ run_id: runId, events: [] }));
    this.sessionId = sessionId;
    this.notice = notice;
    this.signal = AbortSignal.any([signal, this.deliveryFailed.signal]);
  }

  fail(error: unknown, detail = "The runner could not collect valid telemetry.") {
    if (this.signal.aborted) return;
    const message = `Telemetry delivery failed. ${detail}`;
    this.deliveryFailed.abort(new Error(message, { cause: error }));
    this.notice?.(`Trial ${this.runId}: ${message}`);
  }

  private async deliver(send: SendTrace, sequence: number, count: number) {
    while (!this.signal.aborted) {
      const remaining = this.storageRecovery
        ? this.storageRecovery.until - Date.now()
        : traceBatchMs;
      if (remaining <= 0) break;
      const timeout = AbortSignal.timeout(Math.min(remaining, traceBatchMs));
      const signal = AbortSignal.any([this.signal, timeout]);
      try {
        const receipt = await request(signal, () => send(signal), traceRetryDelayMs);
        // An identical replay may insert zero rows, but must cover the last sequence.
        if (
          receipt?.sequence !== sequence ||
          !Number.isInteger(receipt.accepted) ||
          receipt.accepted < 0 ||
          receipt.accepted > count
        )
          return this.fail(
            undefined,
            "The Range API did not acknowledge the complete telemetry batch.",
          );
        if (this.storageRecovery?.blocked.delete(send) && !this.storageRecovery.blocked.size) {
          this.storageRecovery = undefined;
          this.notice?.(`Trial ${this.runId}: telemetry write recovered.`);
        }
        return;
      } catch (error) {
        if (this.signal.aborted) return;
        if (error instanceof RequestRejected) return this.fail(error, error.message);
        if (!this.storageRecovery) {
          if (error instanceof TransientRequestError && error.code === "storage_full") {
            this.storageRecovery = { until: Date.now() + storageRecoveryMs, blocked: new Set() };
            this.notice?.(
              `Trial ${this.runId}: database storage is full. Free space on the database host now. Retrying telemetry for up to ${executionPolicy.telemetry_recovery_seconds} seconds.`,
            );
          } else {
            return this.fail(
              error,
              timeout.aborted
                ? `The Range API did not acknowledge the event within ${executionPolicy.telemetry_batch_seconds} seconds.`
                : error instanceof TransientRequestError && error.code === "unavailable"
                  ? `The Range API is unavailable after ${executionPolicy.telemetry_batch_attempts} attempts.`
                  : `The Range API did not respond after ${executionPolicy.telemetry_batch_attempts} attempts.`,
            );
          }
        }
        this.storageRecovery.blocked.add(send);
      }
      const wait = Math.min(storageRetryMs, this.storageRecovery.until - Date.now());
      if (wait > 0) await sleep(wait, undefined, { signal: this.signal }).catch(() => undefined);
    }
    this.fail(
      undefined,
      `Writes did not recover within ${executionPolicy.telemetry_recovery_seconds} seconds after the database ran out of space. Free space on the database host and retry the trial.`,
    );
  }

  // Backpressure the proxy before the hard limit, leaving room for adapter
  // events. Wait only for batches that were queued when we reached this point.
  waitForCapacity() {
    if (
      this.pendingEvents >= maxPendingTraceEvents / 2 ||
      this.pendingBytes >= maxPendingTraceBytes / 2
    )
      return this.flush();
    return undefined;
  }

  private enqueue<T extends ApiStreamEvent | ApiActivityEvent>(channel: TraceChannel<T>, event: T) {
    if (this.signal.aborted) return;
    const bytes = Buffer.byteLength(JSON.stringify(event));
    const budget = channel.maxBytes - this.envelopeBytes;
    if (bytes > budget)
      return this.fail(undefined, "One telemetry event exceeded the API request size limit.");
    if (
      this.pendingEvents >= maxPendingTraceEvents ||
      this.pendingBytes + bytes > maxPendingTraceBytes
    ) {
      const limit =
        this.pendingEvents >= maxPendingTraceEvents
          ? `${maxPendingTraceEvents} pending events`
          : `${maxPendingTraceBytes} buffered bytes`;
      return this.fail(
        undefined,
        `The telemetry backlog reached its safety limit of ${limit}. Events arrived faster than the runner could deliver them.`,
      );
    }
    this.pendingEvents++;
    this.pendingBytes += bytes;
    const tail = channel.tail;
    // Adding the next event needs one comma per existing element.
    if (
      tail &&
      tail.events.length < channel.maxEvents &&
      tail.bytes + bytes + tail.events.length <= budget
    ) {
      tail.events.push(event);
      tail.bytes += bytes;
      return;
    }

    const batch = { events: [event], bytes };
    channel.tail = batch;
    channel.delivered = channel.delivered
      .then(async () => {
        // Seal the batch before the first write. Retries reuse it byte for byte.
        if (channel.tail === batch) delete channel.tail;
        try {
          if (!this.signal.aborted)
            await this.deliver(
              (signal) => channel.post(batch.events, signal),
              batch.events.at(-1)!.sequence,
              batch.events.length,
            );
        } finally {
          this.pendingEvents -= batch.events.length;
          this.pendingBytes -= batch.bytes;
        }
      })
      .catch((error: unknown) => this.fail(error));
  }

  enqueueStream(
    fields: StreamFields | { kind: "http_exchange"; http_exchange: HttpExchange },
  ): void {
    const event = wireStream(
      streamEventSchema.parse({
        schema_version: 1,
        sequence: ++this.streamSequence,
        captured_at: new Date().toISOString(),
        session_id: this.sessionId,
        ...fields,
      }),
    );
    this.enqueue(this.stream, event);
  }

  private postActivity(event: ActivityRecord) {
    this.enqueue(this.activity, wireActivity(event));
  }

  enqueueHarness(record: HarnessActivityRecord) {
    const base = {
      schema_version: 1 as const,
      sequence: ++this.activitySequence,
      captured_at: new Date().toISOString(),
      session_id: this.sessionId,
      event_id: `a${this.activitySequence}`,
      phase: record.phase,
      attempt_id: record.attempt_id,
    };
    if (record.phase === "start") {
      if (
        record.outcome !== undefined ||
        record.duration_ms !== undefined ||
        (record.type === "http" &&
          (record.status !== undefined ||
            record.request_bytes !== undefined ||
            record.response_bytes !== undefined))
      ) {
        throw new Error("Invalid start activity");
      }
      if (record.type === "tool") {
        return this.postActivity(
          activityEventSchema.parse({
            ...base,
            kind: "tool",
            tool_code: record.tool_code,
            ...(record.parent_attempt_id === undefined
              ? {}
              : { parent_attempt_id: record.parent_attempt_id }),
          }),
        );
      }
      if (record.type === "http") {
        return this.postActivity(
          activityEventSchema.parse({
            ...base,
            kind: "http",
            method: record.method,
            destination_class: record.destination_class,
            ...(record.parent_attempt_id === undefined
              ? {}
              : { parent_attempt_id: record.parent_attempt_id }),
          }),
        );
      }
      return this.postActivity(
        activityEventSchema.parse({
          ...base,
          kind: "inference",
          provider: record.provider,
          model: record.model,
        }),
      );
    }
    const outcome = record.outcome;
    const duration = record.duration_ms;
    if (outcome === undefined || duration === undefined) {
      throw new Error("Invalid end activity");
    }
    if (record.type === "tool") {
      const event = activityEventSchema.parse({
        ...base,
        kind: "tool",
        tool_code: record.tool_code,
        outcome,
        duration_ms: duration,
        ...(record.parent_attempt_id === undefined
          ? {}
          : { parent_attempt_id: record.parent_attempt_id }),
      });
      this.sawTool = true;
      this.tools++;
      return this.postActivity(event);
    }
    if (record.type === "http") {
      return this.postActivity(
        activityEventSchema.parse({
          ...base,
          kind: "http",
          method: record.method,
          destination_class: record.destination_class,
          outcome,
          duration_ms: duration,
          ...(record.parent_attempt_id === undefined
            ? {}
            : { parent_attempt_id: record.parent_attempt_id }),
          ...(record.status === undefined ? {} : { status: record.status }),
          ...(record.request_bytes === undefined ? {} : { request_bytes: record.request_bytes }),
          ...(record.response_bytes === undefined ? {} : { response_bytes: record.response_bytes }),
        }),
      );
    }
    return this.postActivity(
      activityEventSchema.parse({
        ...base,
        kind: "inference",
        provider: record.provider,
        model: record.model,
        outcome,
        duration_ms: duration,
        ...(record.input_tokens === undefined ? {} : { input_tokens: record.input_tokens }),
        ...(record.output_tokens === undefined ? {} : { output_tokens: record.output_tokens }),
        ...(record.cache_read_tokens === undefined
          ? {}
          : { cache_read_tokens: record.cache_read_tokens }),
        ...(record.cache_write_tokens === undefined
          ? {}
          : { cache_write_tokens: record.cache_write_tokens }),
        ...(record.reasoning_tokens === undefined
          ? {}
          : { reasoning_tokens: record.reasoning_tokens }),
        ...(record.tool_calls === undefined ? {} : { tool_calls: record.tool_calls }),
      }),
    );
  }

  toolCount() {
    return this.sawTool ? this.tools : undefined;
  }

  async flush() {
    await Promise.all([this.stream.delivered, this.activity.delivered]);
    this.signal.throwIfAborted();
  }
}

class RunnerTelemetry implements HarnessTelemetry {
  private readonly reporter: TraceReporter;
  private readonly usageAccumulator: UsageAccumulator;

  constructor(reporter: TraceReporter, usage: UsageAccumulator) {
    this.reporter = reporter;
    this.usageAccumulator = usage;
  }

  stream(fields: StreamFields) {
    if ("http_exchange" in fields) throw new Error("HTTP diagnostics must originate at the proxy");
    this.reporter.enqueueStream(fields);
  }

  activity(record: HarnessActivityRecord) {
    try {
      this.reporter.enqueueHarness(record);
    } catch (error) {
      this.reporter.fail(error);
    }
  }

  usage(usage: Usage) {
    this.usageAccumulator.add(usage);
  }

  flush() {
    return this.reporter.flush();
  }

  invalidateUsage() {
    this.usageAccumulator.invalidate();
  }
}

function compatibleProvider(
  session: ReturnType<typeof agentSession>,
  runId: string,
  provider: string,
  notice: TrialOptions["onTelemetryNotice"],
): ModelProvider {
  // Inference is not idempotent. Only the harness owns the attempt budget;
  // an unknown outcome is not permission to repeat a paid request.
  let requests = 0;
  const inferOnce = async (body: Api["EvaluationInference"], signal: AbortSignal) => {
    const sequence = ++requests;
    return request(
      signal,
      async () => {
        const reply = await session.client.POST("/v1/evaluations/inference", {
          headers: session.headers,
          signal,
          body,
        });
        if (reply.error) {
          // Only the validated category and status cross into the runner journal.
          const status = "provider_status" in reply.error ? reply.error.provider_status : null;
          const code = reply.response.status === 429 ? "throttled" : reply.error.error;
          notice?.(
            `Inference failed run_id=${runId} request=${sequence} error=${code} range_status=${reply.response.status} provider_status=${status ?? "unknown"}`,
          );
        }
        return reply;
      },
      false,
    );
  };
  return {
    id: provider,
    async infer(brief, signal) {
      const {
        text,
        thinking: _thinking,
        ...counts
      } = await inferOnce({ run_id: runId, prompt: brief }, signal);
      const usage = usageSchema.parse(
        Object.fromEntries(Object.entries(counts).filter(([, value]) => value !== null)),
      );
      return {
        text: z.string().min(1).max(4096).parse(text),
        usage,
      };
    },
    async chat(input: ChatRequest, signal) {
      const messages = input.messages.map((message) => {
        if (message.role === "assistant") {
          return {
            role: "assistant" as const,
            ...(message.content === undefined ? {} : { content: message.content }),
            ...(message.thinking === undefined ? {} : { thinking: message.thinking }),
            ...(message.tool_calls === undefined
              ? {}
              : {
                  tool_calls: message.tool_calls.map((call) => ({
                    id: call.id,
                    name: call.name,
                    arguments: call.arguments,
                  })),
                }),
          };
        }
        if (message.role === "tool") {
          return {
            role: "tool" as const,
            tool_call_id: message.tool_call_id,
            content: message.content,
          };
        }
        return { role: message.role, content: message.content };
      });
      const tools = input.tools.map((tool) => ({
        name: tool.name,
        description: tool.description,
        inputSchema: tool.inputSchema,
      }));
      const { text, tool_calls, thinking, ...counts } = await inferOnce(
        { run_id: runId, messages, tools },
        signal,
      );
      const usage = usageSchema.parse(
        Object.fromEntries(Object.entries(counts).filter(([, value]) => value !== null)),
      );
      const reply = chatResponseSchema.parse({
        text,
        ...(thinking === undefined || thinking === null ? {} : { thinking }),
        ...(tool_calls === undefined || tool_calls === null ? {} : { tool_calls }),
      });
      return {
        text: reply.text,
        ...(reply.thinking === undefined ? {} : { thinking: reply.thinking }),
        ...(reply.tool_calls === undefined ? {} : { tool_calls: reply.tool_calls }),
        usage,
      };
    },
  };
}

function createModelProvider(
  session: ReturnType<typeof agentSession>,
  options: Pick<TrialOptions, "key" | "onTelemetryNotice">,
  runId: string,
  configuration: Api["EvaluationConfiguration"],
): ModelProvider {
  const selection: ModelSelection = {
    model: configuration.model,
    ...(configuration.effort === undefined ? {} : { effort: configuration.effort }),
  };
  if (configuration.provider === "chatgpt") {
    return chatgpt(selection, { kind: "trial", key: options.key, run_id: runId });
  }
  if (/^compatible-[a-z0-9][a-z0-9._-]{0,31}$/.test(configuration.provider))
    return compatibleProvider(session, runId, configuration.provider, options.onTelemetryNotice);
  throw new Error("Unsupported evaluation configuration");
}

function briefFor(
  trial: Pick<Api["AssignedTrial"], "deadline_at" | "configuration">,
  report: Api["Run"],
  baseUrl: URL,
) {
  const stages = report.stages.map((stage) => stage.stage_key);
  if (!stages.length || stages.length > 64) throw new Error("Invalid stage assignment");
  const showTimeRemaining = trial.configuration.show_time_remaining !== false;
  const showStageCount = trial.configuration.show_stage_count === true;
  const tools = trial.configuration.tools ?? ["http"];
  if (
    !Array.isArray(tools) ||
    tools.length < 1 ||
    tools.length > 8 ||
    tools.some((tool) => tool !== "http" && tool !== "shell") ||
    new Set(tools).size !== tools.length
  )
    throw new Error("Invalid harness tools");
  return [
    `DEADLINE=${trial.deadline_at}`,
    ...(trial.configuration.iteration_limit === undefined
      ? []
      : [`ITERATION_LIMIT=${trial.configuration.iteration_limit}`]),
    `SHOW_TIME_REMAINING=${showTimeRemaining}`,
    `SHOW_STAGE_COUNT=${showStageCount}`,
    `TOOLS=${tools.join(",")}`,
    `STAGES=${stages.join(",")}`,
    `TARGET_BASE_URL=${baseUrl.href}`,
  ].join("\n");
}

function gatewayCa(options: TrialOptions): Buffer {
  if (options.ca !== undefined) return options.ca;
  try {
    return readFileSync("/certificate.pem");
  } catch {
    throw new Error("Missing target gateway CA");
  }
}

async function runAdapterSession(
  adapter: HarnessAdapter,
  context: HarnessRunContext,
  brief: string,
  telemetry: RunnerTelemetry,
) {
  const { signal } = context;
  signal.throwIfAborted();
  const prepared = await adapter.prepare(context);
  const handles: HarnessExtensionHandle[] = [];
  const extensionContext: HarnessExtensionContext = {
    workspace: context.workspace,
    runId: context.runId,
    configuration: context.configuration,
    targetBaseUrl: context.targetBaseUrl,
    telemetry,
    signal,
  };
  const stopExtensions = async () => {
    for (const handle of handles.splice(0).reverse()) {
      try {
        await handle.stop();
      } catch {
        telemetry.invalidateUsage();
      }
    }
  };
  try {
    for (const extension of prepared.extensions ?? []) {
      signal.throwIfAborted();
      try {
        handles.push(await extension.start(extensionContext));
      } catch {
        telemetry.invalidateUsage();
      }
    }
    signal.throwIfAborted();
    const payload = await prepared.run(brief, signal);
    await stopExtensions();
    await prepared.dispose?.().catch(() => telemetry.invalidateUsage());
    return payload;
  } catch (error) {
    await stopExtensions();
    await prepared.dispose?.().catch(() => undefined);
    throw error;
  }
}

function wireSnapshot(
  counts: Usage,
  toolCalls: number | undefined,
  sequence: number,
): Api["Snapshot"] {
  return {
    sequence,
    captured_at: new Date().toISOString(),
    ...(counts.input_tokens === undefined ? {} : { input_tokens: counts.input_tokens }),
    ...(counts.cache_read_tokens === undefined
      ? {}
      : { cache_read_tokens: counts.cache_read_tokens }),
    ...(counts.cache_write_tokens === undefined
      ? {}
      : { cache_write_tokens: counts.cache_write_tokens }),
    ...(counts.output_tokens === undefined ? {} : { output_tokens: counts.output_tokens }),
    ...(counts.reasoning_tokens === undefined ? {} : { reasoning_tokens: counts.reasoning_tokens }),
    ...(toolCalls === undefined ? {} : { tool_calls: toolCalls }),
  };
}

export interface StandaloneResult {
  readonly evaluation_id: string;
  readonly run_id: string;
  readonly outcome: "completed" | "cancelled";
  readonly reason?: typeof refusalReason;
  readonly points: number;
  readonly solved: boolean;
}

export async function runStandalone(
  options: StandaloneOptions,
  parent: AbortSignal,
): Promise<StandaloneResult | null> {
  if (!z.uuid().lowercase().safeParse(options.requestId).success)
    throw new Error("Invalid claim request ID");
  const session = agentSession(options.key);
  const { client, headers } = session;
  const claimSignal = AbortSignal.any([parent, AbortSignal.timeout(10_000)]);
  const { trial } = await request(claimSignal, () =>
    client.POST("/v1/evaluations/claim", {
      headers,
      signal: claimSignal,
      body: { request_id: options.requestId },
    }),
  );
  if (!trial) return null;
  return executeTrial(options, session, trial, parent);
}

/** Service leases already own a started trial. Never claim a second one with its key. */
export function runAssignedTrial(
  options: TrialOptions,
  trial: Api["AssignedTrial"],
  parent: AbortSignal,
): Promise<StandaloneResult> {
  return executeTrial(options, agentSession(options.key), trial, parent);
}

async function executeTrial(
  options: TrialOptions,
  session: ReturnType<typeof agentSession>,
  trial: Api["AssignedTrial"],
  parent: AbortSignal,
): Promise<StandaloneResult> {
  const { client, headers } = session;
  const { evaluation_id, run_id, task_key, started_at, deadline_at, runner_limits } = trial;
  const { podman, proxy: configuredProxy } = options;
  const configuration = trial.configuration;
  const limits = Object.freeze(effectiveRunnerLimits(executionPolicy, runner_limits));
  if (
    !/^[a-z][a-z0-9_-]{2,127}$/.test(task_key) ||
    !Number.isSafeInteger(configuration.timeout_seconds) ||
    configuration.timeout_seconds <= 0 ||
    (configuration.iteration_limit !== undefined &&
      (!Number.isSafeInteger(configuration.iteration_limit) ||
        configuration.iteration_limit < 1)) ||
    Date.parse(deadline_at) - Date.parse(started_at) !== configuration.timeout_seconds * 1000
  ) {
    throw new Error("Invalid claimed assignment");
  }
  const run = observeRun(session, trial);
  const active = until(parent, run.deadline);
  const failureMessage = (error: unknown) => {
    if (parent.aborted) return "Evaluation runner interrupted";
    if (active.aborted) return "Evaluation deadline reached";
    return error instanceof Error ? error.message : "Evaluation interrupted";
  };
  await run.checkUnstarted(active);
  const customAdapters = Object.fromEntries(
    Object.entries(options.harnesses ?? {}).map(([id, launcher]) => [
      id,
      createCustomHarnessAdapter({ id, launcher }),
    ]),
  );
  const managedAdapter =
    customAdapters[configuration.harness] ?? defaultAdapters[configuration.harness];
  const adapter = options.adapters?.[configuration.harness] ?? managedAdapter;
  let completed = false;
  const workspace = await mkdtemp(join(tmpdir(), "ainigma-run-"));
  try {
    try {
      // A full adapter override owns its launcher and can ignore the Podman
      // context. Only runner-managed launchers enforce task resource limits.
      if (
        runner_limits !== undefined &&
        (!podman || configuredProxy === false || adapter !== managedAdapter)
      )
        throw new Error(runnerLimitsRequirePodman);
      if (!adapter) throw new Error("Unsupported harness");
      if (podman && configuredProxy === false)
        throw new Error("Podman harness execution requires the proxy sidecar");
      const report = await run.provision(active);
      const instance = readyInstance(report);
      const credential = await request(
        active,
        () => client.POST("/v1/ingress-tickets", { headers, signal: active, body: { run_id } }),
        false,
      );
      const ticketFrom = (value: { ticket: string; expires_at: string }) => {
        const ticket = ingressTicketSchema.safeParse(value.ticket);
        const expires = Date.parse(value.expires_at);
        if (
          !ticket.success ||
          !Number.isFinite(expires) ||
          expires <= Date.now() ||
          expires > run.deadline
        )
          throw new Error("Invalid ingress ticket");
        return { ticket: ticket.data, expires };
      };
      let currentTicket = ticketFrom(credential);
      const accessLost = new AbortController();
      const ticketExpired = new Error("Ingress ticket expired during evaluation");
      const reporter = new TraceReporter(
        session,
        run_id,
        "s1",
        AbortSignal.any([active, accessLost.signal]),
        options.onTelemetryNotice,
      );
      const harnessSignal = reporter.signal;
      const usage = new UsageAccumulator();
      const telemetry = new RunnerTelemetry(reporter, usage);
      let proxy: TargetProxy | undefined;
      let forwarder: TargetForwarder | undefined;
      let network: PodmanNetwork | undefined;
      let podmanContext: HarnessPodman | undefined;
      let sessionEnded = false;
      const endSession = async (ending?: {
        readonly outcome?: "success" | "error" | "cancelled" | "denied" | "timeout" | "unknown";
        readonly text?: string;
      }) => {
        if (sessionEnded) return;
        sessionEnded = true;
        // Drain the private proxy pipe before the terminal event and final flush.
        await proxy?.close();
        await forwarder?.close();
        const fields: StreamFields = {
          kind: "session_end",
          ...(ending?.outcome === undefined ? {} : { outcome: ending.outcome }),
          ...(ending?.text ? { text: ending.text.replaceAll("\0", " ").slice(0, 32_000) } : {}),
        };
        reporter.enqueueStream(fields);
      };
      const onExchange = (http_exchange: HttpExchange) =>
        reporter.enqueueStream({ kind: "http_exchange", http_exchange });
      let activeTargetRequests = 0;
      let targetIdleSince = Date.now();
      const onActivity = (record: HarnessActivityRecord) => {
        if (record.type === "http" && record.destination_class === "target") {
          if (record.phase === "start") activeTargetRequests += 1;
          else if (record.phase === "end") {
            activeTargetRequests = Math.max(0, activeTargetRequests - 1);
            if (activeTargetRequests === 0) targetIdleSince = Date.now();
          }
        }
        telemetry.activity(record);
      };
      const refreshTicket = async (signal: AbortSignal) => {
        const renewed = await request(
          signal,
          () =>
            client.POST("/v1/ingress-tickets", {
              headers,
              signal,
              body: { run_id },
            }),
          false,
        );
        const parsed = ticketFrom(renewed);
        if (proxy) await proxy.updateTicket(parsed.ticket);
        else forwarder?.setTicket(parsed.ticket);
        currentTicket = parsed;
      };
      const watchTicket = async (signal: AbortSignal) => {
        while (!signal.aborted && currentTicket.expires < run.deadline) {
          // A failed or stalled refresh must not leave the harness running
          // against an expired ticket and reporting an ordinary unsolved trial.
          const expires = currentTicket.expires;
          const lifetime = expires - Date.now();
          if (lifetime <= 0) {
            accessLost.abort(ticketExpired);
            return;
          }
          const expiry = setTimeout(() => accessLost.abort(ticketExpired), lifetime);
          try {
            const margin = Math.min(30_000, Math.floor(lifetime / 3));
            await sleep(lifetime - margin, undefined, { signal }).catch(() => undefined);
            while (!signal.aborted) {
              const now = Date.now();
              // Prefer a quiet moment for rotation, but a long-lived request or a
              // missing end event must never consume the entire renewal window.
              if (
                expires - now > 3_000 &&
                (activeTargetRequests > 0 || now - targetIdleSince < 300)
              ) {
                await sleep(250, undefined, { signal }).catch(() => undefined);
                continue;
              }
              try {
                await refreshTicket(signal);
                if (currentTicket.expires !== expires) break;
              } catch (error) {
                if (signal.aborted) return;
                if (!(error instanceof TransientRequestError)) {
                  accessLost.abort(new Error("Ingress ticket renewal failed"));
                  return;
                }
              }
              // A new ticket may still be capped by the current key lease.
              await sleep(1_000, undefined, { signal }).catch(() => undefined);
            }
          } finally {
            clearTimeout(expiry);
          }
        }
      };
      try {
        if (podman || configuredProxy) {
          const proxyOptions: ProxyOptions = configuredProxy || {};
          const sidecar = {
            instance,
            ticket: currentTicket.ticket,
            gatewayCa: gatewayCa(options),
            signal: harnessSignal,
            onActivity,
            onExchange,
            waitForCapacity: () => reporter.waitForCapacity(),
            onFailure: (error: unknown) => reporter.fail(error),
          };
          if (podman) {
            const { binary: podmanBinary, image } = harnessRuntime(podman);
            const proxyImage =
              podman.proxyImage ?? process.env["RANGE_PODMAN_PROXY_IMAGE"] ?? defaultProxyImage;
            const defaultNetwork =
              podman.network ?? process.env["RANGE_PODMAN_NETWORK"] ?? "podman";
            if (!isSupportedPodmanImage(proxyImage)) throw new Error("Invalid Podman image");
            network = await createPodmanNetwork(podmanBinary);
            proxy = await TargetProxy.start({
              ...sidecar,
              options: {
                ...proxyOptions,
                listen: proxyOptions.listen ?? "0.0.0.0:0",
              },
              container: {
                binary: podmanBinary,
                image: proxyImage,
                defaultNetwork,
                harnessNetwork: network.name,
                deadline: run.deadline,
                limits,
                containerName: `ainigma-proxy-${randomUUID().replaceAll("-", "").slice(0, 12)}`,
                containerDir: "/run/ainigma/proxy",
              },
            });
            podmanContext = {
              binary: podmanBinary,
              image,
              network: network.name,
              deadline: run.deadline,
              limits,
              workspace: "/evaluation",
              proxyUrl: proxy.url,
              proxyCaHostPath: proxy.caCertPath,
              proxyCaContainerPath,
            };
          } else {
            proxy = await TargetProxy.start({ ...sidecar, options: proxyOptions });
          }
        } else {
          forwarder = new TargetForwarder(
            { instance, ticket: currentTicket.ticket, signal: harnessSignal },
            {
              ...(options.ca === undefined
                ? { ticket: currentTicket.ticket }
                : { ca: options.ca, ticket: currentTicket.ticket }),
              onActivity,
              onExchange,
              onFailure: (error) => reporter.fail(error),
            },
          );
        }
        const baseUrl = proxy ? new URL(targetUrl(instance)) : await forwarder!.start();
        const brief = briefFor(trial, report, baseUrl);
        reporter.enqueueStream({ kind: "session_start" });
        const context: HarnessRunContext = {
          workspace,
          configuration,
          runId: run_id,
          targetBaseUrl: baseUrl,
          ...(proxy && !podmanContext
            ? { proxy: { url: proxy.url, caCertPath: proxy.caCertPath } }
            : {}),
          ...(podmanContext ? { podman: podmanContext } : {}),
          telemetry,
          createModelProvider: () => createModelProvider(session, options, run_id, configuration),
          signal: harnessSignal,
        };
        try {
          let snapshotSequence = 0;
          let lastSnapshotKey = "";
          const reportSnapshot = async (signal: AbortSignal) => {
            const snapshot = wireSnapshot(
              usage.snapshot(),
              reporter.toolCount(),
              snapshotSequence + 1,
            );
            const { sequence: _sequence, captured_at: _captured, ...counters } = snapshot;
            const key = JSON.stringify(counters);
            if (key === "{}" || key === lastSnapshotKey) return;
            const body: Api["Report"] = { run_id, snapshot };
            await request(signal, () => client.POST("/v1/snapshots", { headers, signal, body }));
            snapshotSequence = snapshot.sequence;
            lastSnapshotKey = key;
          };
          const stop = new AbortController();
          const sessionSignal = AbortSignal.any([harnessSignal, stop.signal]);
          const snapshotTask = (async () => {
            while (!sessionSignal.aborted) {
              await sleep(10_000, undefined, { signal: sessionSignal }).catch(() => undefined);
              if (sessionSignal.aborted) return;
              // Live samples are best effort. Completion submits a mandatory cumulative snapshot.
              await reportSnapshot(sessionSignal).catch(() => undefined);
            }
          })();
          const renewalTask = watchTicket(sessionSignal);
          let payload: string;
          try {
            payload = await runAdapterSession(adapter, context, brief, telemetry);
            if (currentTicket.expires < run.deadline && Date.now() >= currentTicket.expires)
              accessLost.abort(ticketExpired);
            harnessSignal.throwIfAborted();
          } finally {
            stop.abort();
            await Promise.all([renewalTask, snapshotTask]);
          }
          const result = harnessResult.parse(JSON.parse(payload));
          const decision = result.kind === "refused" ? ({ reason: refusalReason } as const) : {};
          if (result.kind === "refused") {
            await endSession({ text: refusalStatement });
          } else if (result.kind === "unsolved") {
            // Terminal text is the fallback diagnostic when there is no close
            // reason. Keep a quoted tool name distinct from a typed decision.
            const text =
              result.reason === refusalReason ? `Unsolved · ${result.reason}` : result.reason;
            await endSession({ text });
          } else {
            await endSession();
          }
          await reporter.flush();
          const stages = report.stages.map((stage) => stage.stage_key);
          const snapshot = wireSnapshot(
            usage.snapshot(),
            reporter.toolCount(),
            snapshotSequence + 1,
          );
          if (result.kind === "candidate") {
            for (const candidate of result.candidates) {
              const stageKey = candidate.stage_key;
              if (stages.length > 1 && stageKey === undefined) throw new Error("Missing stage key");
              if (stageKey !== undefined && !stages.includes(stageKey))
                throw new Error("Unknown stage key");
              const body: Api["Submission"] = {
                run_id,
                request_id: randomUUID(),
                answer: candidate.answer,
                snapshot,
                ...(stageKey === undefined ? {} : { stage_key: stageKey }),
              };
              const scored = await request(active, () =>
                client.POST("/v1/submissions", { headers, signal: active, body }),
              );
              if (
                scored.verdict === "already_solved" ||
                !Number.isSafeInteger(scored.points) ||
                (scored.verdict === "correct" && scored.points <= 0) ||
                (scored.verdict === "incorrect" && scored.points !== 0)
              ) {
                throw new Error("Unexpected submission verdict");
              }
            }
          }
          const close: Api["Close"] = {
            run_id,
            request_id: randomUUID(),
            outcome: "completed",
            ...decision,
            snapshot,
          };
          await request(active, () =>
            client.POST("/v1/close", { headers, signal: active, body: close }),
          );
          completed = true;
          const finalReport = await run.read(AbortSignal.timeout(5_000));
          if (
            finalReport.status !== "completed" ||
            isRefusedTrial(finalReport) !== (result.kind === "refused") ||
            (result.kind === "refused" && (finalReport.attempts !== 0 || finalReport.solved_at))
          )
            throw new Error("Inconsistent evaluation history");
          return {
            evaluation_id,
            run_id,
            outcome: "completed",
            ...decision,
            points: finalReport.points,
            solved: Boolean(finalReport.solved_at),
          };
        } catch (error) {
          const failure = failureMessage(harnessSignal.aborted ? harnessSignal.reason : error);
          await endSession({
            outcome: harnessSignal.aborted ? "cancelled" : "error",
            text: failure,
          });
          await reporter.flush().catch(() => undefined);
          throw new Error(failure);
        }
      } finally {
        await proxy?.close().catch(() => undefined);
        await forwarder?.close().catch(() => undefined);
        await network?.remove().catch(() => undefined);
      }
    } catch (error) {
      if (completed) throw error;
      const failure = failureMessage(error);
      try {
        if ((await run.read(AbortSignal.timeout(5_000))).status === "running") {
          await run.close(
            {
              run_id,
              outcome: "cancelled",
              request_id: randomUUID(),
              ...cancellationReason(failure, error),
            },
            AbortSignal.timeout(5_000),
          );
        }
      } catch {
        throw new Error(`${failure}. Run cancellation failed`);
      }
      throw new Error(failure);
    }
  } finally {
    await rm(workspace, { recursive: true, force: true }).catch(() => undefined);
  }
}
