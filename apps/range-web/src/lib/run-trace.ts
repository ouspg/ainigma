import type { components } from "@ainigma/range-client";

import { count, duration, timestamp } from "./format.ts";

export type StreamEvent = components["schemas"]["StreamEvent"];
export type ActivityEvent = components["schemas"]["ActivityEvent"];
type HttpExchange = components["schemas"]["HttpExchange"];
export type HttpExchangeEvent = Pick<StreamEvent, "sequence" | "session_id"> & {
  http_exchange: HttpExchange;
};
type ToolCode = components["schemas"]["ToolCode"];
type TraceOutcome = components["schemas"]["TraceOutcome"];
type DestinationClass = components["schemas"]["DestinationClass"];

// Keep all fetched trace history. The API paginates storage; deletion is explicit.
export const streamEventLimit = Number.POSITIVE_INFINITY;
export const activityEventLimit = Number.POSITIVE_INFINITY;
export const streamTextLimit = 32768;
export const tracePageSize = 100;
export const tracePageLoopLimit = Number.POSITIVE_INFINITY;

export type TraceState<T extends { sequence: number }> = {
  events: T[];
  cursor: number | undefined;
  total: number;
};

export function emptyTraceState<T extends { sequence: number }>(): TraceState<T> {
  return { events: [], cursor: undefined, total: 0 };
}

export function mergeTracePage<T extends { sequence: number }>(
  state: TraceState<T>,
  page: { events: readonly T[]; next_after: number | null },
  limit: number,
): TraceState<T> {
  const bySequence = new Map<number, T>();
  for (const event of state.events) bySequence.set(event.sequence, event);
  let added = 0;
  for (const event of page.events) {
    if (state.cursor !== undefined && event.sequence <= state.cursor) continue;
    if (bySequence.has(event.sequence)) continue;
    bySequence.set(event.sequence, event);
    added += 1;
  }
  const events = [...bySequence.values()].sort((left, right) => left.sequence - right.sequence);
  const bounded = events.length > limit ? events.slice(events.length - limit) : events;
  let cursor = state.cursor;
  for (const event of page.events) {
    if (cursor === undefined || event.sequence > cursor) cursor = event.sequence;
  }
  if (page.next_after !== null && (cursor === undefined || page.next_after > cursor))
    cursor = page.next_after;
  return { events: bounded, cursor, total: state.total + added };
}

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
  kind: StreamEvent["kind"];
  iteration: number | null;
  heading: string;
  meta: string;
  text: string | null;
};

export function streamEventView(event: StreamEvent): StreamEventView {
  let heading = streamKindHeadings[event.kind];
  const meta: string[] = [];
  if (event.kind === "iteration_start") {
    if (event.iteration != null) heading = `Iteration ${count(event.iteration)} started`;
  } else if (event.kind === "iteration_end") {
    if (event.iteration != null) heading = `Iteration ${count(event.iteration)} ended`;
    if (event.outcome) heading += ` · ${outcomeLabels[event.outcome]}`;
  } else if (event.kind === "session_end") {
    if (event.outcome) heading += ` · ${outcomeLabels[event.outcome]}`;
  } else if (
    event.kind === "assistant_thought" ||
    event.kind === "assistant_message" ||
    event.kind === "user_message"
  ) {
    if (event.iteration != null) meta.push(`Iteration ${count(event.iteration)}`);
  } else if (event.kind === "tool_call") {
    heading = `Tool call · ${event.tool_name ?? toolCodeLabel(event.tool_code)}`;
    if (event.tool_name) meta.push(`Code ${toolCodeLabel(event.tool_code)}`);
  } else if (event.kind === "tool_result") {
    heading = `Tool result · ${event.tool_name ?? toolCodeLabel(event.tool_code)} · ${outcomeLabels[event.outcome ?? "unknown"]}`;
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
  outcome: string;
  session_id: string;
  exchange: HttpExchange | null;
};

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
  phase: "Start → End" | "Start only" | "End only";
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

type ActivityGroup = {
  start?: ActivityEvent;
  end?: ActivityEvent;
  first: number;
};

function activityKey(session: string, kind: ActivityEvent["kind"], attempt: string) {
  return `${session}\u0000${kind}\u0000${attempt}`;
}

export function activityRows(
  events: readonly ActivityEvent[],
  exchanges: readonly HttpExchangeEvent[] = [],
): ActivityRowView[] {
  const exchangesByKey = new Map(
    exchanges.map(({ session_id, http_exchange }) => [
      activityKey(session_id, "http", http_exchange.attempt_id),
      http_exchange,
    ]),
  );
  const ordered = [...events].sort((left, right) => left.sequence - right.sequence);
  const groups = new Map<string, ActivityGroup>();
  for (const event of ordered) {
    const key = activityKey(event.session_id, event.kind, event.attempt_id);
    let group = groups.get(key);
    if (!group) {
      group = { first: event.sequence };
      groups.set(key, group);
    }
    if (event.phase === "start") {
      if (!group.start) group.start = event;
    } else group.end = event;
  }
  return [...groups.entries()]
    .sort(([, left], [, right]) => left.first - right.first)
    .flatMap(([key, group]) => {
      const base = group.start ?? group.end;
      if (!base) return [];
      return [activityRow(key, group.start, group.end, base, exchangesByKey.get(key) ?? null)];
    });
}

function activityRow(
  key: string,
  start: ActivityEvent | undefined,
  end: ActivityEvent | undefined,
  base: ActivityEvent,
  exchange: HttpExchange | null,
): ActivityRowView {
  const phase: ActivityRowView["phase"] =
    start && end ? "Start → End" : start ? "Start only" : "End only";
  const outcome = end?.outcome ?? "unknown";
  const outcomeLabel = outcomeLabels[outcome];
  const durationMs = end?.duration_ms ?? null;
  const details: [string, string][] = [
    ["Outcome", outcomeLabel],
    ["Duration", duration(durationMs)],
    ["Session", base.session_id],
    ["Attempt", base.attempt_id],
  ];
  const parent = end?.parent_attempt_id ?? start?.parent_attempt_id;
  if (parent) details.push(["Parent attempt", parent]);
  if (start) details.push(["Started", timestamp(start.captured_at)]);
  if (end) details.push(["Ended", timestamp(end.captured_at)]);

  const row = {
    key,
    phase,
    details,
    attempt_id: base.attempt_id,
    parent_attempt_id: parent ?? null,
    outcome,
    duration_ms: durationMs,
    tool_code: base.kind === "tool" ? (base.tool_code ?? null) : null,
    provider: base.kind === "inference" ? (base.provider ?? null) : null,
    model: base.kind === "inference" ? (base.model ?? null) : null,
    input_tokens: end?.input_tokens ?? null,
    output_tokens: end?.output_tokens ?? null,
    cache_read_tokens: end?.cache_read_tokens ?? null,
    cache_write_tokens: end?.cache_write_tokens ?? null,
    reasoning_tokens: end?.reasoning_tokens ?? null,
    tool_calls: end?.tool_calls ?? null,
  };
  if (base.kind === "http") {
    const http: HttpActivityView = {
      method: base.method ?? "Unknown",
      destination: destinationLabels[base.destination_class ?? "unknown"],
      captured_at: base.captured_at,
      status: end?.status ?? null,
      duration_ms: durationMs,
      request_bytes: end?.request_bytes ?? null,
      response_bytes: end?.response_bytes ?? null,
      outcome: outcomeLabel,
      session_id: base.session_id,
      exchange,
    };
    details.unshift(
      ["Method", http.method],
      ["Destination", exchange?.url ?? http.destination],
      ["Status", http.status === null ? "Unknown" : String(http.status)],
      ["Request bytes", count(http.request_bytes)],
      ["Response bytes", count(http.response_bytes)],
    );
    return { ...row, kind: base.kind, heading: "HTTP request", http };
  }
  if (base.kind === "tool") {
    details.unshift(["Tool code", toolCodeLabel(base.tool_code)]);
    return { ...row, kind: base.kind, heading: "Tool call" };
  }
  details.unshift(["Provider", base.provider ?? "Unknown"], ["Model", base.model ?? "Unknown"]);
  return { ...row, kind: base.kind, heading: "Inference request" };
}
