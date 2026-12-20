import type { components } from "@ainigma/range-client";

import { count, duration } from "./format.ts";
import { followRun, followingMessage, retryingMessage } from "./run-follow.ts";
import {
  activityEventLimit,
  activityRows,
  emptyTraceState,
  mergeTracePage,
  streamEventLimit,
  streamEventView,
  tracePageLoopLimit,
  tracePageSize,
  type ActivityEvent,
  type ActivityRowView,
  type HttpExchangeEvent,
  type StreamEvent,
  type StreamEventView,
  type TraceState,
} from "./run-trace.ts";

type EvaluationTrial = components["schemas"]["EvaluationTrial"];
type StreamPage = components["schemas"]["StreamPage"];
type ActivityPage = components["schemas"]["ActivityPage"];
type Run = components["schemas"]["Run"];
export type Evaluation = components["schemas"]["EvaluationDetail"];
export type EvaluationUsage = Readonly<{
  input_tokens: number | null;
  uncached_input_tokens: number | null;
  output_tokens: number | null;
  cache_read_tokens: number | null;
  cache_write_tokens: number | null;
  reasoning_tokens: number | null;
  tool_calls: number | null;
  cache_hit_percent: number | null;
  http_requests: number;
}>;

export type LiveReply<T> = { readonly data?: T; readonly status: number } | undefined;
export type TraceKind = "stream" | "telemetry" | "usage";
export type TraceAvailability = "pending" | "ready" | "retry" | "unavailable";

type MutableRunTrace = {
  stream: TraceState<StreamEvent>;
  httpExchanges: TraceState<HttpExchangeEvent>;
  telemetry: TraceState<ActivityEvent>;
  streamStatus: TraceAvailability;
  telemetryStatus: TraceAvailability;
  usage: EvaluationUsage | null;
  usageStatus: TraceAvailability;
  finalized: boolean;
};

export type LiveRunTrace = Readonly<MutableRunTrace>;

function emptyRunTrace(): MutableRunTrace {
  return {
    stream: emptyTraceState<StreamEvent>(),
    httpExchanges: emptyTraceState<HttpExchangeEvent>(),
    telemetry: emptyTraceState<ActivityEvent>(),
    streamStatus: "pending",
    telemetryStatus: "pending",
    usage: null,
    usageStatus: "pending",
    finalized: false,
  };
}

/** Unbounded per-run trace state shared by the live evaluation detail. */
export class EvaluationLiveStore {
  readonly #runs = new Map<string, MutableRunTrace>();

  #ensure(runId: string): MutableRunTrace {
    let trace = this.#runs.get(runId);
    if (!trace) {
      trace = emptyRunTrace();
      this.#runs.set(runId, trace);
    }
    return trace;
  }

  state(runId: string): LiveRunTrace {
    return this.#ensure(runId);
  }

  get(runId: string): LiveRunTrace | undefined {
    return this.#runs.get(runId);
  }

  mergeStream(runId: string, page: { events: readonly StreamEvent[]; next_after: number | null }) {
    const trace = this.#ensure(runId);
    const stream: StreamEvent[] = [];
    const exchanges: HttpExchangeEvent[] = [];
    let cursor = page.next_after;
    for (const event of page.events) {
      if (cursor === null || event.sequence > cursor) cursor = event.sequence;
      if (event.kind === "http_exchange") {
        if (event.http_exchange) {
          exchanges.push({
            sequence: event.sequence,
            session_id: event.session_id,
            http_exchange: event.http_exchange,
          });
        }
      } else {
        stream.push(event);
      }
    }
    // Both retained histories share the cursor of the original stream page.
    trace.stream = mergeTracePage(
      trace.stream,
      { events: stream, next_after: cursor },
      streamEventLimit,
    );
    trace.httpExchanges = mergeTracePage(
      trace.httpExchanges,
      { events: exchanges, next_after: cursor },
      activityEventLimit,
    );
    trace.streamStatus = "ready";
  }

  mergeTelemetry(
    runId: string,
    page: { events: readonly ActivityEvent[]; next_after: number | null },
  ) {
    const trace = this.#ensure(runId);
    trace.telemetry = mergeTracePage(trace.telemetry, page, activityEventLimit);
    trace.telemetryStatus = "ready";
  }

  mergeUsage(runId: string, run: Run) {
    const trace = this.#ensure(runId);
    trace.usage = {
      input_tokens: run.input_tokens ?? null,
      uncached_input_tokens: run.uncached_input_tokens,
      output_tokens: run.output_tokens,
      cache_read_tokens: run.cache_read_tokens ?? null,
      cache_write_tokens: run.cache_write_tokens,
      reasoning_tokens: run.reasoning_tokens,
      tool_calls: run.tool_calls,
      cache_hit_percent: run.cache_hit_percent ?? null,
      http_requests: run.http_requests,
    };
    trace.usageStatus = "ready";
  }

  setStatus(runId: string, kind: TraceKind, status: TraceAvailability) {
    const trace = this.#ensure(runId);
    if (kind === "stream") trace.streamStatus = status;
    else if (kind === "telemetry") trace.telemetryStatus = status;
    else trace.usageStatus = status;
  }

  setFinalized(runId: string) {
    this.#ensure(runId).finalized = true;
  }

  isFinalized(runId: string) {
    return this.#runs.get(runId)?.finalized === true;
  }

  clear() {
    this.#runs.clear();
  }
}

type TraceTask = {
  readonly runId: string;
  readonly kind: TraceKind;
  readonly terminal: boolean;
};

export interface TracePollOptions {
  readonly store: EvaluationLiveStore;
  readonly signal: AbortSignal;
  readonly concurrency?: number;
  readonly fetchStream: (
    runId: string,
    after: number | undefined,
    signal: AbortSignal,
  ) => Promise<LiveReply<StreamPage>>;
  readonly fetchTelemetry: (
    runId: string,
    after: number | undefined,
    signal: AbortSignal,
  ) => Promise<LiveReply<ActivityPage>>;
  readonly fetchRun?: (runId: string, signal: AbortSignal) => Promise<LiveReply<Run>>;
}

async function runBounded<T>(
  items: readonly T[],
  limit: number,
  worker: (item: T) => Promise<void>,
) {
  let next = 0;
  const workers = Array.from({ length: Math.min(limit, items.length) }, async () => {
    for (;;) {
      const index = next++;
      if (index >= items.length) return;
      await worker(items[index]!);
    }
  });
  await Promise.all(workers);
}

function traceStatus(kind: TraceKind, status: TraceAvailability, total: number, retained: number) {
  if (kind === "usage") {
    if (status === "pending") return "Waiting for inference usage…";
    if (status === "retry") return "Inference usage temporarily unavailable. Retrying…";
    if (status === "unavailable") return "Inference usage unavailable for this run.";
    return "";
  }
  if (status === "pending") {
    return kind === "stream" ? "Waiting for stream events…" : "Waiting for telemetry activity…";
  }
  if (status === "retry") {
    return kind === "stream"
      ? "Stream temporarily unavailable. Retrying…"
      : "Telemetry temporarily unavailable. Retrying…";
  }
  if (status === "unavailable") {
    return kind === "stream"
      ? "Stream unavailable for this run."
      : "Telemetry unavailable for this run.";
  }
  if (total === 0) {
    return kind === "stream" ? "No stream events recorded." : "No telemetry activity recorded.";
  }
  const base = `${count(total)} ${kind === "stream" ? "stream" : "telemetry"} ${
    total === 1 ? "event" : "events"
  } · Oldest first`;
  return total > retained ? `${base} · Showing latest ${count(retained)} of ${count(total)}` : base;
}

export type LiveStreamView = {
  readonly status: TraceAvailability;
  readonly message: string;
  readonly total: number;
  readonly retained: number;
  readonly rows: readonly StreamEventView[];
};

export type LiveTelemetryView = {
  readonly status: TraceAvailability;
  readonly message: string;
  readonly total: number;
  readonly retained: number;
  readonly omittedHttpExchanges: number;
  readonly rows: readonly ActivityRowView[];
};

export type LiveTrialView = {
  readonly key: string;
  readonly run_id: string;
  readonly task_id: string;
  readonly task_key: string;
  readonly repetition: number;
  readonly status: EvaluationTrial["status"];
  readonly points: number | null;
  readonly max_points: number;
  readonly elapsed_ms: number | null;
  readonly reason: string | null;
  readonly telemetryWarning: EvaluationTrial["telemetry_warning"];
  readonly stream: LiveStreamView;
  readonly telemetry: LiveTelemetryView;
  readonly usage: EvaluationUsage | null;
  readonly usageStatus: TraceAvailability;
  readonly usageMessage: string;
};

export type LiveConfigurationView = {
  readonly configuration_index: number;
  readonly configuration: Evaluation["configurations"][number];
  readonly trials: readonly LiveTrialView[];
};

export type LiveEvaluationView = {
  readonly evaluation_id: string;
  readonly trial_count: number;
  readonly configurations: readonly LiveConfigurationView[];
};

function trialReason(trial: EvaluationTrial, trace: MutableRunTrace): string | null {
  const sessionEnd = trace.stream.events.findLast(
    (event) => event.kind === "session_end" && event.text,
  )?.text;
  const iterationText = trace.stream.events.findLast(
    (event) => event.kind === "iteration_end" && event.text,
  )?.text;
  const base = trial.reason ?? sessionEnd ?? iterationText ?? null;
  const lastSessionOutcome = trace.stream.events.findLast(
    (event) => event.kind === "session_end" && event.outcome != null,
  )?.outcome;
  const failureTerminal =
    trial.status === "cancelled" ||
    trial.status === "expired" ||
    (lastSessionOutcome != null && lastSessionOutcome !== "success");
  if (!failureTerminal) return base;
  const lastIteration = trace.stream.events.findLast((event) => event.kind === "iteration_end");
  const failedIteration =
    lastIteration?.iteration != null &&
    (lastIteration.outcome === "error" ||
      lastIteration.outcome === "timeout" ||
      lastIteration.outcome === "denied")
      ? lastIteration
      : undefined;
  const lastInference = trace.telemetry.events.findLast(
    (event) => event.kind === "inference" && event.phase === "end",
  );
  const failedInference =
    lastInference?.outcome === "error" ||
    lastInference?.outcome === "timeout" ||
    lastInference?.outcome === "denied"
      ? lastInference
      : undefined;
  const context: string[] = [];
  if (base !== iterationText && failedIteration?.iteration != null && failedIteration.outcome)
    context.push(
      `Iteration ${count(failedIteration.iteration)} ended with ${failedIteration.outcome}`,
    );
  if (failedInference?.outcome)
    context.push(
      `Inference request ${failedInference.attempt_id} ended with ${failedInference.outcome}` +
        (failedInference.duration_ms == null
          ? ""
          : ` after ${duration(failedInference.duration_ms)}`),
    );
  if (base) return context.length ? `${base} · ${context.join(" · ")}` : base;
  if (context.length) return context.join(" · ");
  const toolFailure = trace.stream.events.findLast(
    (event) => event.kind === "tool_result" && event.outcome != null && event.outcome !== "success",
  );
  if (toolFailure?.outcome)
    return `Tool ${toolFailure.tool_name ?? "request"} ended with ${toolFailure.outcome}`;
  return lastSessionOutcome && lastSessionOutcome !== "success"
    ? `Session ended with ${lastSessionOutcome}`
    : null;
}

function trialView(trial: EvaluationTrial, store: EvaluationLiveStore): LiveTrialView {
  const runId = trial.run_id!;
  const trace = store.state(runId);
  const reason = trialReason(trial, trace);
  return {
    key: `${trial.configuration_index}:${trial.task_id}:${trial.repetition}`,
    run_id: runId,
    task_id: trial.task_id,
    task_key: trial.task_key,
    repetition: trial.repetition,
    status: trial.status,
    points: trial.points,
    max_points: trial.max_points,
    elapsed_ms: trial.elapsed_ms,
    reason,
    telemetryWarning: trial.status === "running" ? trial.telemetry_warning : undefined,
    stream: {
      status: trace.streamStatus,
      message: traceStatus(
        "stream",
        trace.streamStatus,
        trace.stream.total,
        trace.stream.events.length,
      ),
      total: trace.stream.total,
      retained: trace.stream.events.length,
      rows: trace.stream.events.map(streamEventView),
    },
    telemetry: {
      status: trace.telemetryStatus,
      message: traceStatus(
        "telemetry",
        trace.telemetryStatus,
        trace.telemetry.total,
        trace.telemetry.events.length,
      ),
      total: trace.telemetry.total,
      retained: trace.telemetry.events.length,
      omittedHttpExchanges: trace.httpExchanges.total - trace.httpExchanges.events.length,
      rows: activityRows(trace.telemetry.events, trace.httpExchanges.events),
    },
    usage: trace.usage,
    usageStatus: trace.usageStatus,
    usageMessage: traceStatus("usage", trace.usageStatus, 0, 0),
  };
}

export function liveEvaluationView(
  evaluation: Evaluation,
  store: EvaluationLiveStore,
): LiveEvaluationView {
  const configurations = evaluation.configurations.flatMap((configuration, index) => {
    const trials = evaluation.trials
      .filter((trial) => trial.configuration_index === index && trial.run_id !== null)
      .toSorted(
        (left, right) =>
          left.task_key.localeCompare(right.task_key) || left.repetition - right.repetition,
      )
      .map((trial) => trialView(trial, store));
    return trials.length ? [{ configuration_index: index, configuration, trials }] : [];
  });
  return {
    evaluation_id: evaluation.evaluation_id,
    trial_count: configurations.reduce((sum, group) => sum + group.trials.length, 0),
    configurations,
  };
}

async function loadTraceKind(
  options: TracePollOptions,
  task: TraceTask,
  drain: boolean,
): Promise<"continue" | "retry" | "stop"> {
  if (task.kind === "usage") {
    if (!options.fetchRun) return "continue";
    let reply: LiveReply<Run>;
    try {
      reply = await options.fetchRun(task.runId, options.signal);
    } catch {
      reply = { status: 0 };
    }
    if (options.signal.aborted) return "stop";
    if (!reply) return "stop";
    if (!reply.data) {
      if (reply.status === 401) return "stop";
      if (reply.status === 403 || reply.status === 404) {
        options.store.setStatus(task.runId, "usage", "unavailable");
        return "continue";
      }
      options.store.setStatus(task.runId, "usage", "retry");
      return "retry";
    }
    options.store.mergeUsage(task.runId, reply.data);
    return "continue";
  }
  for (let page = 0; page < tracePageLoopLimit; page += 1) {
    if (options.signal.aborted) return "stop";
    const current = options.store.state(task.runId);
    const before = task.kind === "stream" ? current.stream : current.telemetry;
    let reply: LiveReply<StreamPage | ActivityPage>;
    try {
      reply =
        task.kind === "stream"
          ? await options.fetchStream(task.runId, before.cursor, options.signal)
          : await options.fetchTelemetry(task.runId, before.cursor, options.signal);
    } catch {
      reply = { status: 0 };
    }
    if (options.signal.aborted) return "stop";
    if (!reply) return "stop";
    if (!reply.data) {
      if (reply.status === 401) return "stop";
      if (reply.status === 403 || reply.status === 404) {
        options.store.setStatus(task.runId, task.kind, "unavailable");
        return "continue";
      }
      options.store.setStatus(task.runId, task.kind, "retry");
      return "retry";
    }
    if (task.kind === "stream") {
      options.store.mergeStream(task.runId, reply.data as StreamPage);
    } else {
      options.store.mergeTelemetry(task.runId, reply.data as ActivityPage);
    }
    if (reply.data.next_after === null) return "continue";
    const next = options.store.state(task.runId);
    const cursor = (task.kind === "stream" ? next.stream : next.telemetry).cursor;
    if (cursor === before.cursor) return "continue";
    if (task.kind === "telemetry" && !drain && reply.data.events.length < tracePageSize)
      return "continue";
  }
  return "continue";
}

/** Fetch all started trials' traces once. Finalized terminal runs are retained and skipped. */
export async function refreshEvaluationTraces(
  options: TracePollOptions,
  evaluation: Evaluation,
): Promise<"continue" | "retry" | "stop"> {
  if (options.signal.aborted) return "stop";
  const tasks: TraceTask[] = [];
  const terminalRuns = new Set<string>();
  const evaluationTerminal = evaluation.status !== "queued" && evaluation.status !== "running";
  for (const trial of evaluation.trials) {
    if (trial.run_id === null) continue;
    const terminal =
      evaluationTerminal || (trial.status !== "running" && trial.status !== "queued");
    if (terminal) terminalRuns.add(trial.run_id);
    if (terminal && options.store.isFinalized(trial.run_id)) continue;
    const trace = options.store.state(trial.run_id);
    for (const kind of ["stream", "telemetry"] as const) {
      const status = kind === "stream" ? trace.streamStatus : trace.telemetryStatus;
      if (status === "unavailable") continue;
      tasks.push({ runId: trial.run_id, kind, terminal });
    }
    if (
      options.fetchRun &&
      !(terminal && (trace.usageStatus === "ready" || trace.usageStatus === "unavailable"))
    ) {
      tasks.push({ runId: trial.run_id, kind: "usage", terminal });
    }
  }
  if (!tasks.length) return "continue";
  let retry = false;
  let stop = false;
  const concurrency = Math.max(1, Math.min(options.concurrency ?? 4, 16));
  await runBounded(tasks, concurrency, async (task) => {
    if (stop || options.signal.aborted) {
      stop = true;
      return;
    }
    const result = await loadTraceKind(options, task, task.terminal);
    if (result === "stop") stop = true;
    else if (result === "retry") retry = true;
  });
  if (stop) return "stop";
  for (const runId of terminalRuns) {
    const trace = options.store.state(runId);
    const settled =
      trace.streamStatus !== "pending" &&
      trace.streamStatus !== "retry" &&
      trace.telemetryStatus !== "pending" &&
      trace.telemetryStatus !== "retry" &&
      (!options.fetchRun || (trace.usageStatus !== "pending" && trace.usageStatus !== "retry"));
    if (settled) options.store.setFinalized(runId);
  }
  return retry ? "retry" : "continue";
}

export interface EvaluationLiveOptions extends TracePollOptions {
  readonly evaluationId: string;
  readonly visible: () => boolean;
  readonly fetchEvaluation: (signal: AbortSignal) => Promise<LiveReply<Evaluation>>;
  readonly onEvaluation: (evaluation: Evaluation) => void;
  readonly onUpdate: () => void;
  readonly onMessage: (message: string, tone?: "error" | "success" | "neutral") => void;
  readonly initialResult?: "continue" | "retry";
}

/** Follow one active evaluation until it reaches a terminal status or its signal stops. */
export function startEvaluationLive(options: EvaluationLiveOptions): () => void {
  const controller = new AbortController();
  const signal = AbortSignal.any([options.signal, controller.signal]);
  const traceOptions: TracePollOptions = { ...options, signal };
  options.onMessage(followingMessage);
  followRun(
    signal,
    options.visible,
    async () => {
      if (signal.aborted) return "stop";
      let reply: LiveReply<Evaluation>;
      try {
        reply = await options.fetchEvaluation(signal);
      } catch {
        reply = { status: 0 };
      }
      if (signal.aborted) return "stop";
      if (!reply) return "stop";
      if (!reply.data) {
        if (reply.status === 401 || reply.status === 403 || reply.status === 404) {
          options.onMessage("This evaluation is no longer available.", "error");
          return "stop";
        }
        options.onMessage(
          reply.status === 507
            ? `Database storage is full. Free space on the database host now. ${retryingMessage}`
            : retryingMessage,
          "error",
        );
        return "retry";
      }
      const evaluation = reply.data;
      if (evaluation.evaluation_id !== options.evaluationId) {
        options.onMessage(retryingMessage, "error");
        return "retry";
      }
      options.onEvaluation(evaluation);
      const traces = await refreshEvaluationTraces(traceOptions, evaluation);
      options.onUpdate();
      if (traces === "stop") return "stop";
      const terminal = evaluation.status !== "queued" && evaluation.status !== "running";
      if (terminal) {
        options.onMessage(
          traces === "retry"
            ? "Evaluation finished. Some traces are still loading; refresh to retry."
            : "Evaluation finished. Live updates stopped.",
          traces === "retry" ? "error" : "neutral",
        );
        return "stop";
      }
      if (traces === "retry") {
        options.onMessage(retryingMessage, "error");
        return "retry";
      }
      options.onMessage(followingMessage);
      return "continue";
    },
    options.initialResult,
  );
  return () => controller.abort();
}
