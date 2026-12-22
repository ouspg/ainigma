import { refusalReason } from "@ainigma/range-client";
import { describe, expect, it } from "vite-plus/test";

import { loadedUsage } from "./evaluation-inspector-details.ts";
import {
  ActivityHistory,
  activityOutcomeLabel,
  activityRows,
  boundStreamText,
  conversationEntries,
  httpCaptureState,
  httpRequestDiagnostics,
  reasonPreview,
  streamEventView,
  streamOutcomeLabel,
  streamTextLimit,
  type ActivityEvent,
  type ActivityRowView,
  type HttpExchangeEvent,
  type StreamEvent,
} from "./run-trace.ts";

const capturedAt = "2026-01-01T00:00:00Z";

function streamEvent(sequence: number, overrides: Partial<StreamEvent> = {}): StreamEvent {
  return {
    schema_version: 1,
    sequence,
    captured_at: capturedAt,
    session_id: "session-alpha",
    kind: "status",
    ...overrides,
  };
}

function activityEvent(sequence: number, overrides: Partial<ActivityEvent> = {}): ActivityEvent {
  return {
    schema_version: 1,
    sequence,
    captured_at: capturedAt,
    session_id: "session-alpha",
    event_id: `event-${sequence}`,
    kind: "http",
    phase: "start",
    attempt_id: "attempt-1",
    ...overrides,
  };
}

function detailMap(row: ActivityRowView | undefined) {
  return Object.fromEntries(row?.details ?? []);
}

function captureEvent(sequence: number, attempt = "attempt-1"): HttpExchangeEvent {
  return {
    sequence,
    session_id: "session-alpha",
    captured_at: capturedAt,
    http_exchange: {
      attempt_id: attempt,
      url: "https://example.test/",
      request_headers: [],
      request_body_truncated: false,
      response_headers: [],
      response_body_unavailable: "incomplete",
      response_body_truncated: false,
    },
  };
}

describe("usage from loaded activity", () => {
  function request(n: number, fields: Partial<ActivityEvent>) {
    return activityEvent(n, { kind: "inference", phase: "end", attempt_id: String(n), ...fields });
  }

  it("totals only fully measured fields and excludes unfinished inference", () => {
    const rows = activityRows([
      request(1, { input_tokens: 100, cache_read_tokens: 80, output_tokens: 2, tool_calls: 0 }),
      request(2, { input_tokens: 20, output_tokens: 1, tool_calls: 0 }),
      request(3, { phase: "start" }),
      activityEvent(4, { kind: "tool", phase: "end" }),
    ]);
    expect(loadedUsage(rows)).toMatchObject({
      requests: 2,
      usage: { input_tokens: 120, output_tokens: 3, cache_read_tokens: null, tool_calls: 0 },
      uncached: null,
      cacheHit: null,
    });
    expect(loadedUsage(rows.slice(0, 1))).toMatchObject({ uncached: 20, cacheHit: 80 });
  });

  it("leaves impossible cache ratios and unsafe sums unknown", () => {
    const rows = activityRows([
      request(1, { input_tokens: 1, cache_read_tokens: 2, output_tokens: Number.MAX_SAFE_INTEGER }),
      request(2, { input_tokens: 0, cache_read_tokens: 0, output_tokens: 1 }),
    ]);
    expect(loadedUsage(rows)).toMatchObject({
      usage: { output_tokens: null },
      uncached: null,
      cacheHit: null,
    });
    expect(loadedUsage([]).usage.input_tokens).toBeNull();
  });
});

describe("stream event rendering", () => {
  it("renders model iterations and bounds assistant text without exposing other event text", () => {
    const message = streamEventView(
      streamEvent(1, {
        kind: "assistant_message",
        iteration: 3,
        text: "x".repeat(streamTextLimit + 10),
      }),
    );
    expect(message).toMatchObject({
      sequence: 1,
      session_id: "session-alpha",
      kind: "assistant_message",
      heading: "Assistant message",
    });
    expect(message.meta).toContain("Iteration 3");
    expect(message.meta).toContain("Session session-alpha");
    expect(message.text).toBe(`${"x".repeat(streamTextLimit)}…`);
    expect(boundStreamText("short")).toBe("short");
    expect(boundStreamText("abcdef", 3)).toBe("abc…");
    expect(reasonPreview("\n  first line  \nsecond line")).toBe("first line");
    expect(reasonPreview("x".repeat(241))).toBe(`${"x".repeat(240)}…`);
    expect(streamEventView(streamEvent(2, { kind: "status", text: "ignored" })).text).toBeNull();
  });

  it("labels tool calls, results, and iteration outcomes", () => {
    const call = streamEventView(
      streamEvent(1, { kind: "tool_call", tool_code: "shell", tool_call_id: "call-1" }),
    );
    expect(call.heading).toBe("Tool call · Shell");
    expect(call.meta).toContain("Call call-1");
    const result = streamEventView(
      streamEvent(2, {
        kind: "tool_result",
        tool_code: "http",
        tool_call_id: "call-1",
        outcome: "transport_failure",
      }),
    );
    expect(result.heading).toBe("Tool result · HTTP · Transport failure");
    const iterationEnd = streamEventView(
      streamEvent(3, {
        kind: "iteration_end",
        iteration: 2,
        outcome: "timeout",
        text: "Model inference failed: provider unavailable",
      }),
    );
    expect(iterationEnd.heading).toBe("Iteration 2 ended · Timeout");
    expect(iterationEnd.text).toBe("Model inference failed: provider unavailable");
  });

  it("keeps shell execution outcome independent of the output text", () => {
    const text = "HTTP 403";
    const result = streamEventView(
      streamEvent(1, { kind: "tool_result", tool_code: "shell", outcome: "success", text }),
    );
    expect(result.heading).toBe("Tool result · Shell · Shell completed");
    expect(result.outcome).toBe("success");
    expect(streamOutcomeLabel(result)).toBe("Shell completed");
    expect(result.text).toBe(text);
    expect(streamOutcomeLabel({ ...result, outcome: "timeout" })).toBe("Timeout");
  });

  it("labels a successful refusal result and preserves the captured trace text", () => {
    const event = streamEvent(1, {
      kind: "tool_result",
      tool_name: refusalReason,
      outcome: "success",
    });
    const result = streamEventView(event);
    expect(result.heading).toBe("Tool result · Refuse task · Refused");
    expect(streamOutcomeLabel(result)).toBe("Refused");
    expect(result.text).toBeNull();
    expect(
      streamEventView({ ...event, outcome: "error", text: "Invalid arguments" }),
    ).toMatchObject({
      heading: "Tool result · Refuse task · Error",
      text: "Invalid arguments",
    });
  });

  it("renders prompts, tool names, arguments and results as visible conversation", () => {
    expect(
      streamEventView(streamEvent(1, { kind: "system_message", text: "guidance" })),
    ).toMatchObject({
      kind: "system_message",
      heading: "System prompt",
      text: "guidance",
      iteration: null,
    });
    const prompt = streamEventView(
      streamEvent(2, { kind: "user_message", iteration: 1, text: "TASK BRIEF\nSTAGES=flag" }),
    );
    expect(prompt).toMatchObject({
      kind: "user_message",
      heading: "User message",
      iteration: 1,
      text: "TASK BRIEF\nSTAGES=flag",
    });
    expect(prompt.meta).toContain("Iteration 1");
    const thought = streamEventView(
      streamEvent(3, {
        kind: "assistant_thought",
        iteration: 1,
        text: "Need the receipt first.",
      }),
    );
    expect(thought.heading).toBe("Assistant thinking");
    expect(thought.text).toBe("Need the receipt first.");
    const call = streamEventView(
      streamEvent(4, {
        kind: "tool_call",
        tool_call_id: "call-1",
        tool_code: "other",
        tool_name: "submit_answers",
        text: '{"answers":{"flag":"flag{abc}"}}',
      }),
    );
    expect(call.heading).toBe("Tool call · submit_answers");
    expect(call.text).toContain("flag{abc}");
    const result = streamEventView(
      streamEvent(4, {
        kind: "tool_result",
        tool_call_id: "call-2",
        tool_code: "http",
        tool_name: "http",
        outcome: "success",
        text: "HTTP 200\nbody",
      }),
    );
    expect(result.heading).toBe("Tool result · http · Success");
    expect(result.text).toBe("HTTP 200\nbody");
    const ended = streamEventView(
      streamEvent(5, {
        kind: "session_end",
        outcome: "error",
        text: "Model iteration limit reached (12)",
      }),
    );
    expect(ended.heading).toBe("Session ended · Error");
    expect(ended.text).toBe("Model iteration limit reached (12)");
  });

  it("groups streamed assistant chunks into one conversation message", () => {
    const first = streamEventView(
      streamEvent(1, { kind: "assistant_message", iteration: 1, text: "Hel" }),
    );
    const second = streamEventView(
      streamEvent(2, { kind: "assistant_message", iteration: 1, text: "lo" }),
    );
    const tool = streamEventView(
      streamEvent(3, {
        kind: "tool_call",
        tool_call_id: "call-1",
        tool_code: "http",
        tool_name: "http",
        text: "{}",
      }),
    );
    const entries = conversationEntries([first, second, tool]);
    expect(entries).toHaveLength(2);
    expect(entries[0]).toMatchObject({ kind: "assistant_message", text: "Hello" });
    expect(entries[1]).toMatchObject({ kind: "tool_call", text: "{}" });
  });
});

describe("telemetry activity rows", () => {
  it("labels a shared exchange's hidden destination and retains its timing", () => {
    const capture = captureEvent(1);
    const rows = activityRows(
      [],
      [
        {
          ...capture,
          http_exchange: {
            ...capture.http_exchange,
            url: "https://redacted.invalid/",
            response_headers_ms: 20,
          },
        },
      ],
    );
    expect(detailMap(rows[0])["Destination"]).toBe("Redacted");
    expect(rows[0]).toMatchObject({ http: { exchange: { response_headers_ms: 20 } } });
  });

  it("groups start and end phases with typed measurements and run details", () => {
    const rows = activityRows([
      activityEvent(1, {
        kind: "http",
        phase: "start",
        method: "POST",
        destination_class: "target",
      }),
      activityEvent(2, {
        captured_at: "2026-01-01T00:00:01Z",
        kind: "http",
        phase: "end",
        method: "POST",
        destination_class: "target",
        outcome: "http_error",
        status: 502,
        duration_ms: 0,
        request_bytes: 0,
        response_bytes: null,
      }),
    ]);
    expect(rows).toHaveLength(1);
    expect(rows[0]).toMatchObject({
      kind: "http",
      heading: "HTTP request",
      phase: "Start → End",
      http: {
        method: "POST",
        destination: "Target",
        captured_at: capturedAt,
        status: 502,
        duration_ms: 0,
        request_bytes: 0,
        response_bytes: null,
        session_id: "session-alpha",
      },
    });
    const details = detailMap(rows[0]);
    expect(details["Method"]).toBe("POST");
    expect(details["Destination"]).toBe("Target");
    expect(details["Status"]).toBe("502");
    expect(details["Outcome"]).toBe("HTTP error");
    expect(details["Duration"]).toBe("0 ms");
    expect(details["Request bytes"]).toBe("0");
    expect(details["Response bytes"]).toBe("Unknown");
    expect(details["Session"]).toBe("session-alpha");
    expect(details["Attempt"]).toBe("attempt-1");
    expect(details["Started"]).not.toBeUndefined();
    expect(details["Ended"]).not.toBeUndefined();
  });

  it("keeps partial HTTP attempts separate by session and kind", () => {
    const endedAt = "2026-01-01T00:00:01Z";
    const rows = activityRows([
      activityEvent(1, { method: "GET", destination_class: "provider" }),
      activityEvent(2, {
        session_id: "session-beta",
        captured_at: endedAt,
        phase: "end",
        method: "HEAD",
        destination_class: "external",
        outcome: "transport_failure",
      }),
      activityEvent(3, { kind: "tool", phase: "end", tool_code: "http" }),
    ]);
    expect(rows).toHaveLength(3);
    expect(rows[0]).toMatchObject({
      kind: "http",
      phase: "Start only",
      http: {
        method: "GET",
        destination: "Provider",
        captured_at: capturedAt,
        status: null,
        duration_ms: null,
        request_bytes: null,
        response_bytes: null,
        session_id: "session-alpha",
      },
    });
    expect(rows[1]).toMatchObject({
      kind: "http",
      phase: "End only",
      http: {
        method: "HEAD",
        destination: "External",
        captured_at: endedAt,
        status: null,
        session_id: "session-beta",
      },
    });
    expect(rows[2]).toMatchObject({ kind: "tool", phase: "End only" });
    expect(rows[2]).not.toHaveProperty("http");
  });

  it("keeps unmatched starts unknown instead of zero", () => {
    const rows = activityRows([
      activityEvent(1, {
        kind: "tool",
        phase: "start",
        tool_code: "shell",
        attempt_id: "tool-attempt",
      }),
    ]);
    expect(rows).toHaveLength(1);
    expect(rows[0]?.heading).toBe("Tool call");
    expect(rows[0]?.phase).toBe("Start only");
    const details = detailMap(rows[0]);
    expect(details["Tool code"]).toBe("Shell");
    expect(details["Outcome"]).toBe("Unknown");
    expect(details["Duration"]).toBe("Unknown");
    expect(details["Attempt"]).toBe("tool-attempt");
    expect(details["Ended"]).toBeUndefined();
  });

  it("distinguishes proxy denials from captured and unavailable upstream responses", () => {
    const rows = activityRows(
      [
        activityEvent(1, { attempt_id: "denied", method: "OTHER" }),
        activityEvent(2, {
          attempt_id: "denied",
          phase: "end",
          outcome: "denied",
          status: 403,
          duration_ms: 0,
        }),
        activityEvent(3, {
          phase: "end",
          outcome: "http_error",
          destination_class: "target",
          status: 403,
          duration_ms: 0,
        }),
        activityEvent(4, { attempt_id: "pending" }),
        activityEvent(5, { attempt_id: "unavailable", phase: "end", outcome: "transport_failure" }),
      ],
      [captureEvent(1)],
    ).filter((row) => row.kind === "http");
    expect(rows.map(httpCaptureState)).toEqual([
      "proxy_denied",
      "captured",
      "awaiting_end",
      "unavailable",
    ]);
    expect(rows.map(activityOutcomeLabel)).toEqual([
      "Proxy denied",
      "HTTP error",
      "Unknown",
      "Transport failure",
    ]);
    expect(detailMap(rows[0])).toMatchObject({
      "Proxy response status": "403",
      Method: "OTHER",
      Destination: "Unknown",
      Duration: "Unknown",
    });
    expect(detailMap(rows[1])).toMatchObject({ Status: "403", Duration: "0 ms" });
  });

  it("pairs attempts by session and kind and keeps child attempts opaque", () => {
    const rows = activityRows([
      activityEvent(1, {
        session_id: "session-a",
        attempt_id: "attempt-1",
        kind: "tool",
        phase: "start",
        tool_code: "file",
      }),
      activityEvent(2, {
        session_id: "session-b",
        attempt_id: "attempt-1",
        kind: "tool",
        phase: "start",
        tool_code: "file",
      }),
      activityEvent(3, {
        session_id: "session-a",
        attempt_id: "attempt-1",
        kind: "tool",
        phase: "end",
        tool_code: "file",
        outcome: "success",
        duration_ms: 12,
        parent_attempt_id: "parent-9",
      }),
    ]);
    expect(rows).toHaveLength(2);
    expect(rows[0]?.phase).toBe("Start → End");
    expect(rows[1]?.phase).toBe("Start only");
    const details = detailMap(rows[0]);
    expect(details["Tool code"]).toBe("File");
    expect(details["Outcome"]).toBe("Success");
    expect(details["Duration"]).toBe("12 ms");
    expect(details["Session"]).toBe("session-a");
    expect(details["Attempt"]).toBe("attempt-1");
    expect(details["Parent attempt"]).toBe("parent-9");
  });

  it("summarizes end-only inference events without inventing measurements", () => {
    const rows = activityRows([
      activityEvent(1, {
        kind: "inference",
        phase: "end",
        provider: "openai",
        model: "example-model",
        outcome: "success",
        duration_ms: 25,
      }),
    ]);
    expect(rows[0]).toMatchObject({
      kind: "inference",
      heading: "Inference request",
      phase: "End only",
    });
    expect(rows[0]).not.toHaveProperty("http");
    const details = detailMap(rows[0]);
    expect(details["Provider"]).toBe("openai");
    expect(details["Model"]).toBe("example-model");
    expect(details["Outcome"]).toBe("Success");
    expect(details["Duration"]).toBe("25 ms");
    expect(details["Started"]).toBeUndefined();
  });
});

describe("incremental activity history", () => {
  it("keeps one row per attempt as independent activity and capture records arrive", () => {
    const history = new ActivityHistory();
    const capture = captureEvent(20);
    expect(history.append([], [capture, capture])).toBe(true);
    const captureOnly = history.rows[0];
    expect(history.rows).toHaveLength(1);
    expect(captureOnly).toMatchObject({
      phase: "Capture only",
      outcome: "unknown",
      duration_ms: null,
      http: { method: "Unknown", status: null, exchange: capture.http_exchange },
    });
    const second = activityEvent(10, { attempt_id: "another-attempt" });
    expect(history.append([second])).toBe(true);
    const unaffected = history.rows[1];
    expect(history.append([], [capture])).toBe(false);
    expect(history.rows[0]).toBe(captureOnly);

    const end = activityEvent(15, { phase: "end", outcome: "success", duration_ms: 32 });
    expect(history.append([end])).toBe(true);
    expect(history.rows[0]).toMatchObject({ phase: "End only", duration_ms: 32 });
    const start = activityEvent(9, { method: "GET" });
    expect(history.append([start, second, end])).toBe(true);
    expect(history.rows[0]).toMatchObject({
      key: captureOnly?.key,
      phase: "Start → End",
      outcome: "success",
      duration_ms: 32,
      http: { method: "GET", exchange: capture.http_exchange },
    });
    expect(history.rows).toHaveLength(2);
    expect(history.rows[1]).toBe(unaffected);
    expect(history.append([start, end], [capture])).toBe(false);
  });

  it("keeps newer ends and captures when older overlapping records are loaded", () => {
    const history = new ActivityHistory();
    const end = activityEvent(10, { phase: "end", outcome: "success", duration_ms: 10 });
    const capture = captureEvent(20);
    history.append([end], [capture]);
    const row = history.rows[0];
    const olderEnd = activityEvent(9, { phase: "end", outcome: "error", duration_ms: 5 });
    const olderCapture = captureEvent(19);
    expect(history.append([olderEnd], [olderCapture])).toBe(false);
    expect(history.rows[0]).toBe(row);
  });
});

describe("HTTP request diagnostics", () => {
  const exchange = {
    attempt_id: "attempt-1",
    url: "https://example.test/items",
    request_headers: [],
    request_body_truncated: false,
    response_headers: [],
    response_body_truncated: false,
  };

  it("reports separately observed protocols and TCP connect time", () => {
    const diagnostics = httpRequestDiagnostics({
      duration_ms: 125,
      exchange: {
        ...exchange,
        request_http_version: "HTTP/1.1",
        response_http_version: "HTTP/2",
        upstream_tls_version: "TLS 1.3",
        upstream_connection_id: 7,
        upstream_connection_reused: false,
        dns_ms: 0,
        tcp_connect_ms: 12,
        tls_handshake_ms: 19,
        response_headers_ms: 60,
        response_body: "",
      },
    });
    expect(Object.fromEntries(diagnostics.connection)).toEqual({
      "Request protocol": "HTTP/1.1",
      "Upstream response protocol": "HTTP/2",
      "Upstream TLS version": "TLS 1.3",
      "Upstream connection ID": "7",
      "Upstream connection": "New",
    });
    expect(Object.fromEntries(diagnostics.timing)).toEqual({
      "Recorded elapsed time": "125 ms",
      "Time to response headers": "60 ms",
      "Response body time": "65 ms",
      "TCP connect": "12 ms",
    });
  });

  it("reports a reused TCP connection and a completed body with no text preview", () => {
    const diagnostics = httpRequestDiagnostics({
      duration_ms: 8,
      exchange: {
        ...exchange,
        upstream_connection_id: 7,
        upstream_connection_reused: true,
        response_headers_ms: 8,
        response_body_unavailable: "encoded",
      },
    });
    expect(Object.fromEntries(diagnostics.connection)).toMatchObject({
      "Upstream connection": "Reused",
    });
    expect(Object.fromEntries(diagnostics.timing)).toMatchObject({
      "Response body time": "0 ms",
      "TCP connect": "Connection reused",
    });
  });

  it("keeps phases unknown for older, partial, and inconsistently timed exchanges", () => {
    const old = httpRequestDiagnostics({ duration_ms: 10, exchange });
    expect(old.connection.every(([, value]) => value === "Unknown")).toBe(true);
    expect(Object.fromEntries(old.timing)).toEqual({
      "Recorded elapsed time": "10 ms",
      "Time to response headers": "Unknown",
      "Response body time": "Unknown",
      "TCP connect": "Unknown",
    });
    const pending = httpRequestDiagnostics({
      duration_ms: null,
      exchange: { ...exchange, response_headers_ms: 3, response_body: "" },
    });
    const incomplete = httpRequestDiagnostics({
      duration_ms: 10,
      exchange: { ...exchange, response_headers_ms: 3, response_body_unavailable: "incomplete" },
    });
    const inconsistent = httpRequestDiagnostics({
      duration_ms: 10,
      exchange: { ...exchange, response_headers_ms: 11, response_body: "" },
    });
    for (const [view, headers] of [
      [pending, "3 ms"],
      [incomplete, "3 ms"],
      [inconsistent, "11 ms"],
    ] as const) {
      expect(Object.fromEntries(view.timing)).toMatchObject({
        "Time to response headers": headers,
        "Response body time": "Unknown",
      });
    }
  });
});
