import {
  isRefusedTrial,
  providerDiagnosticText,
  refusalStatement,
  type components,
} from "@ainigma/range-client";

import { count, duration } from "./format.ts";
import { followRun, followingMessage, retryingMessage } from "./run-follow.ts";
import {
  outcomeLabels,
  type ActivityEvent,
  type ActivityRowView,
  type StreamEvent,
  type StreamEventView,
} from "./run-trace.ts";

type EvaluationTrial = components["schemas"]["EvaluationTrial"];
export type Evaluation = components["schemas"]["EvaluationDetail"];

export function evaluationOwnedBy(
  evaluation: Evaluation | undefined,
  operatorId: string | undefined,
) {
  return !!evaluation?.operator_id && evaluation.operator_id === operatorId;
}

export function trialProviderDiagnostic(
  evaluation: Evaluation | undefined,
  operatorId: string | undefined,
  runId: string,
) {
  if (!evaluation || !evaluationOwnedBy(evaluation, operatorId)) return "";
  const trial = evaluation.trials.find((trial) => trial.run_id === runId);
  return providerDiagnosticText(trial?.provider_diagnostic);
}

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

export type LiveStreamView = {
  readonly status: TraceAvailability;
  readonly message: string;
  readonly rows: readonly StreamEventView[];
};

export type LiveTelemetryView = {
  readonly status: TraceAvailability;
  readonly message: string;
  readonly rows: readonly ActivityRowView[];
};

export type TrialSummary = {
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
  readonly pricing?: EvaluationTrial["pricing"];
};

export type TraceSubject = Pick<TrialSummary, "run_id" | "status" | "points" | "reason">;
export type LiveTrialView = TraceSubject & {
  readonly stream: LiveStreamView;
  readonly telemetry: LiveTelemetryView;
  readonly usage: EvaluationUsage | null;
  readonly usageStatus: TraceAvailability;
  readonly usageMessage: string;
};

export type LiveConfigurationView = {
  readonly configuration_index: number;
  readonly configuration: Evaluation["configurations"][number];
  readonly trials: readonly TrialSummary[];
};

export type LiveEvaluationView = {
  readonly evaluation_id: string;
  readonly trial_count: number;
  readonly configurations: readonly LiveConfigurationView[];
};

function latestSession(stream: readonly StreamEvent[]) {
  const last = stream.at(-1);
  const end = last?.kind === "session_end" ? last : undefined;
  // A trace section can start mid-session, and a restart may reuse a session ID.
  const boundary = stream.findLastIndex(
    (event) =>
      event.session_id !== last?.session_id ||
      event.kind === "session_start" ||
      (event.kind === "session_end" && event !== end),
  );
  return { end, id: last?.session_id, events: boundary < 0 ? stream : stream.slice(boundary + 1) };
}

export function recordedTrialStatus(
  trial: Pick<TraceSubject, "status" | "points" | "reason">,
  stream: readonly StreamEvent[],
) {
  if (isRefusedTrial(trial)) return "Refused";
  const { status } = trial;
  const { end, events } = latestSession(stream);
  if (status === "expired") return "Expired";
  if (status === "cancelled") {
    return end?.outcome === "error" ? "Cancelled · Session error" : "Cancelled";
  }
  if (status !== "completed" || !end) return "Recorded";
  if (end.outcome && end.outcome !== "success")
    return `Session ended · ${outcomeLabels[end.outcome]}`;

  // A call alone can be rejected. Only the accepted result in the terminal session counts.
  const result = events.findLast(
    (event) => event.kind === "tool_result" || event.kind === "tool_call",
  );
  return result?.kind === "tool_result" &&
    result.tool_name === "report_unsolved" &&
    result.outcome === "success"
    ? "Agent reported unsolved (report_unsolved)"
    : "Recorded";
}

export function trialReason(
  trial: TraceSubject,
  stream: readonly StreamEvent[],
  telemetry: readonly ActivityEvent[],
): string | null {
  if (isRefusedTrial(trial)) return refusalStatement;
  const { end, id, events } = latestSession(stream);
  const lastIteration = events.findLast((event) => event.kind === "iteration_end");
  const iterationText = lastIteration?.text;
  const base = trial.reason ?? end?.text ?? iterationText ?? null;
  const lastSessionOutcome = end?.outcome;
  const failureTerminal =
    trial.status === "cancelled" ||
    trial.status === "expired" ||
    (lastSessionOutcome != null && lastSessionOutcome !== "success");
  if (!failureTerminal) return base;
  const failedIteration =
    lastIteration?.iteration != null &&
    (lastIteration.outcome === "error" ||
      lastIteration.outcome === "timeout" ||
      lastIteration.outcome === "denied")
      ? lastIteration
      : undefined;
  const sessionId = id ?? telemetry.at(-1)?.session_id;
  const lastInference = telemetry.findLast(
    (event) => event.session_id === sessionId && event.kind === "inference",
  );
  const failedInference =
    lastInference?.phase === "end" &&
    (lastInference.outcome === "error" ||
      lastInference.outcome === "timeout" ||
      lastInference.outcome === "denied" ||
      lastInference.outcome === "cancelled")
      ? lastInference
      : undefined;
  const context: string[] = [];
  if (base !== iterationText && failedIteration?.iteration != null && failedIteration.outcome)
    context.push(
      `Iteration ${count(failedIteration.iteration)} ended with ${failedIteration.outcome}`,
    );
  if (failedInference?.outcome)
    context.push(
      `Inference request ${failedInference.attempt_id} ` +
        (failedInference.outcome === "cancelled"
          ? "was cancelled"
          : `ended with ${failedInference.outcome}`) +
        (failedInference.duration_ms == null
          ? ""
          : ` after ${duration(failedInference.duration_ms)}`),
    );
  const lastActivity = telemetry.findLast((event) => event.session_id === sessionId);
  if (lastActivity?.phase === "start") {
    const label = { tool: "tool call", inference: "inference request", http: "HTTP request" };
    context.push(`Last recorded ${label[lastActivity.kind]} has no end event`);
  }
  if (base) return context.length ? `${base} · ${context.join(" · ")}` : base;
  if (context.length) return context.join(" · ");
  const toolFailure = events.findLast(
    (event) => event.kind === "tool_result" && event.outcome != null && event.outcome !== "success",
  );
  if (toolFailure?.outcome)
    return `Tool ${toolFailure.tool_name ?? "request"} ended with ${toolFailure.outcome}`;
  return lastSessionOutcome && lastSessionOutcome !== "success"
    ? `Session ended with ${lastSessionOutcome}`
    : null;
}

function trialView(trial: EvaluationTrial): TrialSummary {
  if (!trial.run_id) throw new Error("Missing trial run");
  return {
    key: `${trial.configuration_index}:${trial.task_id}:${trial.repetition}`,
    run_id: trial.run_id,
    task_id: trial.task_id,
    task_key: trial.task_key,
    repetition: trial.repetition,
    status: trial.status,
    points: trial.points,
    max_points: trial.max_points,
    elapsed_ms: trial.elapsed_ms,
    reason: trial.reason ?? null,
    telemetryWarning: trial.status === "running" ? trial.telemetry_warning : undefined,
    pricing: trial.pricing,
  };
}

export function liveEvaluationView(evaluation: Evaluation): LiveEvaluationView {
  const configurations = evaluation.configurations.flatMap((configuration, index) => {
    const trials = evaluation.trials
      .filter((trial) => trial.configuration_index === index && trial.run_id !== null)
      .toSorted(
        (left, right) =>
          left.task_key.localeCompare(right.task_key) || left.repetition - right.repetition,
      )
      .map(trialView);
    return trials.length ? [{ configuration_index: index, configuration, trials }] : [];
  });
  return {
    evaluation_id: evaluation.evaluation_id,
    trial_count: configurations.reduce((sum, group) => sum + group.trials.length, 0),
    configurations,
  };
}

export interface EvaluationLiveOptions {
  readonly signal: AbortSignal;
  readonly evaluationId: string;
  readonly visible: () => boolean;
  readonly fetchEvaluation: (signal: AbortSignal) => Promise<LiveReply<Evaluation>>;
  readonly onEvaluation: (evaluation: Evaluation) => void;
  readonly onMessage: (message: string, tone?: "error" | "success" | "neutral") => void;
  readonly initialResult?: "continue" | "retry";
}

/** Follow one active evaluation until it reaches a terminal status or its signal stops. */
export function startEvaluationLive(options: EvaluationLiveOptions): () => void {
  const controller = new AbortController();
  const signal = AbortSignal.any([options.signal, controller.signal]);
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
      const terminal = evaluation.status !== "queued" && evaluation.status !== "running";
      if (terminal) {
        options.onMessage("Evaluation finished. Live updates stopped.");
        return "stop";
      }
      options.onMessage(followingMessage);
      return "continue";
    },
    options.initialResult,
  );
  return () => controller.abort();
}
