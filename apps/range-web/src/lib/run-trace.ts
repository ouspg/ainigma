import { refusalReason, type components } from "@ainigma/range-client";

import { count, duration, providerLabel, timestamp } from "./format.ts";

export type StreamEvent = components["schemas"]["StreamEvent"];
export type ActivityEvent = components["schemas"]["ActivityEvent"];
type HttpExchange = components["schemas"]["HttpExchange"];
export type HttpExchangeEvent = Pick<StreamEvent, "sequence" | "session_id" | "captured_at"> & {
  http_exchange: HttpExchange;
};
type ToolCode = components["schemas"]["ToolCode"];
type TraceOutcome = components["schemas"]["TraceOutcome"];
type DestinationClass = components["schemas"]["DestinationClass"];

export const streamTextLimit = 32768;
export function boundStreamText(text: string, limit = streamTextLimit): string {
  return text.length > limit ? `${text.slice(0, limit)}…` : text;
}

export function reasonPreview(text: string, limit = 240): string {
  const line =
    text
      .split(/\r?\n/)
      .map((part) => part.trim())
      .find(Boolean) ?? text.trim();
  return line.length > limit ? `${line.slice(0, limit)}…` : line;
}

const toolCodeLabels: Record<ToolCode, string> = {
  shell: "Shell",
  file: "File",
  browser: "Browser",
  http: "HTTP",
  mcp: "MCP",
  delegation: "Delegation",
  other: "Other",
};

export const outcomeLabels: Record<TraceOutcome, string> = {
  success: "Success",
  error: "Error",
  http_error: "HTTP error",
  transport_failure: "Transport failure",
  timeout: "Timeout",
  cancelled: "Cancelled",
  denied: "Denied",
  unknown: "Unknown",
};

const destinationLabels: Record<DestinationClass, string> = {
  target: "Target",
  provider: "Provider",
  external: "External",
  unknown: "Unknown",
};

export function toolCodeLabel(value: ToolCode | null | undefined) {
  return value ? toolCodeLabels[value] : "Unknown";
}

export function streamToolLabel(event: Pick<StreamEvent, "tool_name" | "tool_code">) {
  return event.tool_name === refusalReason
    ? "Refuse task"
    : (event.tool_name ?? toolCodeLabel(event.tool_code));
}

function toolOutcomeLabel(code: ToolCode | null | undefined, outcome: TraceOutcome) {
  if (code === "shell" && outcome === "success") return "Shell completed";
  if (code === "shell" && outcome === "error") return "Shell error";
  return outcomeLabels[outcome];
}

export function streamOutcomeLabel(
  event: Pick<StreamEvent, "kind" | "tool_name" | "tool_code" | "outcome">,
) {
  const { kind, tool_code, outcome } = event;
  if (kind === "tool_result" && event.tool_name === refusalReason && outcome === "success") {
    return "Refused";
  }
  if (kind === "tool_result") return toolOutcomeLabel(tool_code, outcome ?? "unknown");
  return outcome == null ? null : outcomeLabels[outcome];
}

const streamKindHeadings: Record<StreamEvent["kind"], string> = {
  session_start: "Session started",
  session_end: "Session ended",
  iteration_start: "Iteration started",
  iteration_end: "Iteration ended",
  system_message: "System prompt",
  user_message: "User message",
  assistant_thought: "Assistant thinking",
  assistant_message: "Assistant message",
  tool_call: "Tool call",
  tool_result: "Tool result",
  status: "Status",
  http_exchange: "HTTP exchange",
};

export type StreamEventView = {
  sequence: number;
  session_id: string;
  captured_at: string;
  outcome: TraceOutcome | null;
  tool_name: string | null;
  tool_code: ToolCode | null;
  tool_call_id: string | null;
  kind: StreamEvent["kind"];
  iteration: number | null;
  heading: string;
  meta: string;
  text: string | null;
};

export function streamEventView(event: StreamEvent): StreamEventView {
  let heading = streamKindHeadings[event.kind];
  const outcome = streamOutcomeLabel(event);
  const meta: string[] = [];
  if (event.kind === "iteration_start") {
    if (event.iteration != null) heading = `Iteration ${count(event.iteration)} started`;
  } else if (event.kind === "iteration_end") {
    if (event.iteration != null) heading = `Iteration ${count(event.iteration)} ended`;
    if (outcome) heading += ` · ${outcome}`;
  } else if (event.kind === "session_end") {
    if (outcome) heading += ` · ${outcome}`;
  } else if (
    event.kind === "assistant_thought" ||
    event.kind === "assistant_message" ||
    event.kind === "user_message"
  ) {
    if (event.iteration != null) meta.push(`Iteration ${count(event.iteration)}`);
  } else if (event.kind === "tool_call") {
    heading = `Tool call · ${streamToolLabel(event)}`;
    if (event.tool_name) meta.push(`Code ${toolCodeLabel(event.tool_code)}`);
  } else if (event.kind === "tool_result") {
    heading = `Tool result · ${streamToolLabel(event)} · ${outcome ?? outcomeLabels.unknown}`;
    if (event.tool_name) meta.push(`Code ${toolCodeLabel(event.tool_code)}`);
  }
  if (event.tool_call_id) meta.push(`Call ${event.tool_call_id}`);
  meta.push(`Session ${event.session_id}`, timestamp(event.captured_at));
  const text =
    event.text != null &&
    [
      "system_message",
      "user_message",
      "assistant_thought",
      "assistant_message",
      "session_end",
      "iteration_end",
      "tool_call",
      "tool_result",
    ].includes(event.kind)
      ? boundStreamText(event.text)
      : null;
  return {
    sequence: event.sequence,
    session_id: event.session_id,
    kind: event.kind,
    captured_at: event.captured_at,
    outcome: event.outcome ?? null,
    tool_name: event.tool_name ?? null,
    tool_code: event.tool_code ?? null,
    tool_call_id: event.tool_call_id ?? null,
    iteration: event.iteration ?? null,
    heading,
    meta: meta.join(" · "),
    text,
  };
}

export function conversationEntries(rows: readonly StreamEventView[]): StreamEventView[] {
  const result: StreamEventView[] = [];
  for (const row of rows) {
    const previous = result.at(-1);
    if (
      previous &&
      previous.kind === row.kind &&
      previous.session_id === row.session_id &&
      previous.iteration === row.iteration &&
      ["system_message", "user_message", "assistant_thought", "assistant_message"].includes(
        row.kind,
      ) &&
      previous.text !== null &&
      row.text !== null
    ) {
      result[result.length - 1] = { ...previous, text: previous.text + row.text };
      continue;
    }
    result.push(row);
  }
  return result;
}

type HttpActivityView = {
  method: NonNullable<ActivityEvent["method"]> | "Unknown";
  destination: string;
  captured_at: string;
  status: number | null;
  duration_ms: number | null;
  request_bytes: number | null;
  response_bytes: number | null;
  session_id: string;
  exchange: HttpExchange | null;
};

export function isRedactedHttpUrl(url: string | undefined) {
  return url === "https://redacted.invalid/";
}

export function httpRequestDiagnostics({
  exchange,
  duration_ms: elapsed,
}: Pick<HttpActivityView, "exchange" | "duration_ms">) {
  const headers = exchange?.response_headers_ms ?? null;
  const unavailableBody = exchange?.response_body_unavailable;
  const completedBody =
    exchange?.response_body != null ||
    unavailableBody === "binary" ||
    unavailableBody === "encoded" ||
    unavailableBody === "filtered";
  const body =
    completedBody && elapsed !== null && headers !== null && elapsed >= headers
      ? elapsed - headers
      : null;
  const connectionId = exchange?.upstream_connection_id;
  const reused = exchange?.upstream_connection_reused;
  const tcpConnect = exchange?.tcp_connect_ms;
  const tcpConnectTime =
    tcpConnect === undefined && reused === true
      ? "Connection reused"
      : duration(tcpConnect ?? null);

  return {
    connection: [
      ["Request protocol", exchange?.request_http_version ?? "Unknown"],
      ["Upstream response protocol", exchange?.response_http_version ?? "Unknown"],
      ["Upstream TLS version", exchange?.upstream_tls_version ?? "Unknown"],
      ["Upstream connection ID", connectionId === undefined ? "Unknown" : String(connectionId)],
      ["Upstream connection", reused === undefined ? "Unknown" : reused ? "Reused" : "New"],
    ],
    timing: [
      ["Recorded elapsed time", duration(elapsed)],
      ["Time to response headers", duration(headers)],
      ["Response body time", duration(body)],
      ["TCP connect", tcpConnectTime],
    ],
  } as const;
}

export type ActivityRowView = {
  key: string;
  heading: string;
  captured_at: string;
  phase: "Start → End" | "Start only" | "End only" | "Capture only";
  details: readonly (readonly [string, string])[];
  attempt_id: string;
  parent_attempt_id: string | null;
  outcome: TraceOutcome;
  duration_ms: number | null;
  tool_code: ToolCode | null;
  provider: string | null;
  model: string | null;
  input_tokens: number | null;
  output_tokens: number | null;
  cache_read_tokens: number | null;
  cache_write_tokens: number | null;
  reasoning_tokens: number | null;
  tool_calls: number | null;
} & ({ kind: "http"; http: HttpActivityView } | { kind: "tool" | "inference" });

export function activityOutcomeLabel({
  kind,
  tool_code,
  outcome,
}: Pick<ActivityRowView, "kind" | "tool_code" | "outcome">) {
  if (kind === "http" && outcome === "denied") return "Proxy denied";
  return kind === "tool" ? toolOutcomeLabel(tool_code, outcome) : outcomeLabels[outcome];
}

export function httpCaptureState(row: Extract<ActivityRowView, { kind: "http" }>) {
  if (row.outcome === "denied") return "proxy_denied";
  if (row.http.exchange) return "captured";
  return row.phase === "Start only" ? "awaiting_end" : "unavailable";
}

type ActivityGroup = {
  key: string;
  start?: ActivityEvent;
  end?: ActivityEvent;
  capture?: HttpExchangeEvent;
  index?: number;
};

function activityKey(session: string, kind: ActivityEvent["kind"], attempt: string) {
  return `${session}\u0000${kind}\u0000${attempt}`;
}

export function activityRows(
  events: readonly ActivityEvent[],
  exchanges: readonly HttpExchangeEvent[] = [],
): ActivityRowView[] {
  const history = new ActivityHistory();
  history.append(events, exchanges);
  return history.rows.slice();
}

export class ActivityHistory {
  readonly #groups = new Map<string, ActivityGroup>();
  readonly #rows: ActivityRowView[] = [];

  get rows(): readonly ActivityRowView[] {
    return this.#rows;
  }

  #group(key: string) {
    let group = this.#groups.get(key);
    if (!group) {
      group = { key };
      this.#groups.set(key, group);
    }
    return group;
  }

  append(events: readonly ActivityEvent[], exchanges: readonly HttpExchangeEvent[] = []) {
    const changed = new Map<ActivityGroup, ActivityEvent | HttpExchangeEvent>();
    for (const event of [...events].sort((left, right) => left.sequence - right.sequence)) {
      const group = this.#group(activityKey(event.session_id, event.kind, event.attempt_id));
      if (event.phase === "start") {
        if (group.start && group.start.sequence <= event.sequence) continue;
        group.start = event;
      } else {
        if (group.end && group.end.sequence >= event.sequence) continue;
        group.end = event;
      }
      changed.set(group, event);
    }
    // The streams have independent sequence numbers. Keep capture-only rows in
    // their loaded positions when subsequent activity supplies measurements.
    for (const capture of [...exchanges].sort((left, right) => left.sequence - right.sequence)) {
      const group = this.#group(
        activityKey(capture.session_id, "http", capture.http_exchange.attempt_id),
      );
      if (group.capture && group.capture.sequence >= capture.sequence) continue;
      group.capture = capture;
      changed.set(group, capture);
    }
    for (const [group, lastArrival] of changed) {
      const { key, start, end, capture } = group;
      const index = group.index ?? this.#rows.length;
      const base = start ?? end ?? lastArrival;
      this.#rows[index] = activityRow(key, start, end, base, capture?.http_exchange ?? null);
      group.index = index;
    }
    return changed.size > 0;
  }
}

function activityRow(
  key: string,
  start: ActivityEvent | undefined,
  end: ActivityEvent | undefined,
  base: ActivityEvent | HttpExchangeEvent,
  exchange: HttpExchange | null,
): ActivityRowView {
  const event = "http_exchange" in base ? undefined : base;
  const kind = event?.kind ?? "http";
  const phase: ActivityRowView["phase"] = !event
    ? "Capture only"
    : start && end
      ? "Start → End"
      : start
        ? "Start only"
        : "End only";
  const outcome = end?.outcome ?? "unknown";
  const toolCode = kind === "tool" ? (end?.tool_code ?? start?.tool_code ?? null) : null;
  const denied = kind === "http" && outcome === "denied";
  const outcomeLabel = activityOutcomeLabel({ kind, tool_code: toolCode, outcome });
  // The proxy records zero for local denials without measuring a transfer.
  const durationMs = denied && end?.duration_ms === 0 ? null : (end?.duration_ms ?? null);
  const attempt = "attempt_id" in base ? base.attempt_id : base.http_exchange.attempt_id;
  const details: [string, string][] = [
    ["Outcome", outcomeLabel],
    ["Duration", duration(durationMs)],
    ["Session", base.session_id],
    ["Attempt", attempt],
  ];
  const parent = end?.parent_attempt_id ?? start?.parent_attempt_id;
  if (parent) details.push(["Parent attempt", parent]);
  if (start) details.push(["Started", timestamp(start.captured_at)]);
  if (end) details.push(["Ended", timestamp(end.captured_at)]);

  const row = {
    key,
    phase,
    captured_at: base.captured_at,
    details,
    attempt_id: attempt,
    parent_attempt_id: parent ?? null,
    outcome,
    duration_ms: durationMs,
    tool_code: toolCode,
    provider: event?.kind === "inference" && event.provider ? providerLabel(event.provider) : null,
    model: event?.kind === "inference" ? (event.model ?? null) : null,
    input_tokens: end?.input_tokens ?? null,
    output_tokens: end?.output_tokens ?? null,
    cache_read_tokens: end?.cache_read_tokens ?? null,
    cache_write_tokens: end?.cache_write_tokens ?? null,
    reasoning_tokens: end?.reasoning_tokens ?? null,
    tool_calls: end?.tool_calls ?? null,
  };
  if (!event || event.kind === "http") {
    const http: HttpActivityView = {
      method: end?.method ?? start?.method ?? "Unknown",
      destination:
        destinationLabels[end?.destination_class ?? start?.destination_class ?? "unknown"],
      captured_at: base.captured_at,
      status: end?.status ?? null,
      duration_ms: durationMs,
      request_bytes: end?.request_bytes ?? null,
      response_bytes: end?.response_bytes ?? null,
      session_id: base.session_id,
      exchange: denied ? null : exchange,
    };
    details.unshift(
      ["Method", http.method],
      [
        "Destination",
        isRedactedHttpUrl(http.exchange?.url)
          ? "Redacted"
          : (http.exchange?.url ?? http.destination),
      ],
      [
        denied ? "Proxy response status" : "Status",
        http.status === null ? "Unknown" : String(http.status),
      ],
      ["Request bytes", count(http.request_bytes)],
      ["Response bytes", count(http.response_bytes)],
    );
    return { ...row, kind: "http", heading: "HTTP request", http };
  }
  if (event.kind === "tool") {
    details.unshift(["Tool code", toolCodeLabel(toolCode)]);
    return { ...row, kind: event.kind, heading: "Tool call" };
  }
  details.unshift(["Provider", row.provider ?? "Unknown"], ["Model", row.model ?? "Unknown"]);
  return { ...row, kind: event.kind, heading: "Inference request" };
}
