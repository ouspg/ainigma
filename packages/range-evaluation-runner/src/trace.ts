import { z } from "zod";
import { httpExchangeSchema } from "./http-capture.ts";
import {
  activityKind,
  activityPhase,
  count,
  destinationClass,
  harnessActivitySchema,
  maxTraceSequence,
  modelId,
  providerId,
  toolCode,
  traceMethod,
  traceOutcome,
  traceToken,
  type HarnessActivityRecord,
  type ToolCode,
  type TraceMethod,
  type TraceOutcome,
} from "./activity.ts";

export {
  activityKind,
  activityPhase,
  destinationClass,
  harnessActivitySchema,
  maxTraceSequence,
  toolCode,
  traceMethod,
  traceOutcome,
};
export type { HarnessActivityRecord, ToolCode, TraceMethod, TraceOutcome };

export const streamKind = z.enum([
  "session_start",
  "session_end",
  "iteration_start",
  "iteration_end",
  "system_message",
  "user_message",
  "assistant_thought",
  "assistant_message",
  "http_exchange",
  "tool_call",
  "tool_result",
  "status",
]);
export type StreamKind = z.output<typeof streamKind>;

const sessionId = z.string().regex(/^[a-z0-9][a-z0-9_-]{1,63}$/);

// The API rejects contradictory fields too. Keep the same closed union here so
// the runner never emits an invalid record or leaks a forbidden field.
export const streamEventSchema = z
  .strictObject({
    schema_version: z.literal(1),
    sequence: z.int().positive().max(maxTraceSequence),
    captured_at: z.iso.datetime({ offset: true }),
    session_id: sessionId,
    kind: streamKind,
    iteration: z.int().nonnegative().max(2_147_483_647).optional(),
    tool_call_id: traceToken.optional(),
    tool_name: z
      .string()
      .regex(/^[a-z][a-z0-9_-]{0,63}$/)
      .optional(),
    tool_code: toolCode.optional(),
    outcome: traceOutcome.optional(),
    http_exchange: httpExchangeSchema.optional(),
    text: z
      .string()
      .min(1)
      .max(32768)
      .refine((value) => !value.includes("\0"))
      .optional(),
  })
  .refine((event) => {
    if ((event.kind === "http_exchange") !== (event.http_exchange !== undefined)) return false;
    switch (event.kind) {
      case "http_exchange":
      case "session_start":
      case "status":
        return (
          event.iteration === undefined &&
          event.tool_call_id === undefined &&
          event.tool_name === undefined &&
          event.tool_code === undefined &&
          event.outcome === undefined &&
          event.text === undefined
        );
      case "session_end":
        return (
          event.iteration === undefined &&
          event.tool_call_id === undefined &&
          event.tool_name === undefined &&
          event.tool_code === undefined &&
          !["http_error", "transport_failure"].includes(event.outcome ?? "")
        );
      case "iteration_start":
        return (
          event.iteration !== undefined &&
          event.tool_call_id === undefined &&
          event.tool_name === undefined &&
          event.tool_code === undefined &&
          event.outcome === undefined &&
          event.text === undefined
        );
      case "iteration_end":
        return (
          event.iteration !== undefined &&
          event.tool_call_id === undefined &&
          event.tool_name === undefined &&
          event.tool_code === undefined &&
          !["http_error", "transport_failure"].includes(event.outcome ?? "")
        );
      case "system_message":
        return (
          event.text !== undefined &&
          event.iteration === undefined &&
          event.tool_call_id === undefined &&
          event.tool_name === undefined &&
          event.tool_code === undefined &&
          event.outcome === undefined
        );
      case "user_message":
        return (
          event.text !== undefined &&
          event.tool_call_id === undefined &&
          event.tool_name === undefined &&
          event.tool_code === undefined &&
          event.outcome === undefined
        );
      case "assistant_thought":
      case "assistant_message":
        return (
          event.text !== undefined &&
          event.tool_call_id === undefined &&
          event.tool_name === undefined &&
          event.tool_code === undefined &&
          event.outcome === undefined
        );
      case "tool_call":
        return (
          event.iteration === undefined &&
          event.tool_call_id !== undefined &&
          event.tool_code !== undefined &&
          event.outcome === undefined
        );
      case "tool_result":
        return (
          event.iteration === undefined &&
          event.tool_call_id !== undefined &&
          event.tool_code !== undefined &&
          event.outcome !== undefined &&
          !["http_error", "transport_failure"].includes(event.outcome)
        );
    }
  }, "Invalid stream event fields");

export type StreamEvent = z.output<typeof streamEventSchema>;
export type StreamFields = Omit<
  StreamEvent,
  "schema_version" | "sequence" | "captured_at" | "session_id" | "http_exchange" | "kind"
> & { kind: Exclude<StreamKind, "http_exchange"> };

export const activityEventSchema = z
  .strictObject({
    schema_version: z.literal(1),
    sequence: z.int().positive().max(maxTraceSequence),
    captured_at: z.iso.datetime({ offset: true }),
    session_id: sessionId,
    event_id: traceToken,
    kind: activityKind,
    phase: activityPhase,
    attempt_id: traceToken,
    parent_attempt_id: traceToken.optional(),
    tool_code: toolCode.optional(),
    method: traceMethod.optional(),
    destination_class: destinationClass.optional(),
    status: z.int().min(100).max(599).optional(),
    outcome: traceOutcome.optional(),
    duration_ms: count.optional(),
    request_bytes: count.optional(),
    response_bytes: count.optional(),
    provider: providerId.optional(),
    model: modelId.optional(),
    input_tokens: count.optional(),
    output_tokens: count.optional(),
    cache_read_tokens: count.optional(),
    cache_write_tokens: count.optional(),
    reasoning_tokens: count.optional(),
    tool_calls: count.optional(),
  })
  .refine((event) => {
    const start = event.phase === "start";
    const usageFields = [
      event.input_tokens,
      event.output_tokens,
      event.cache_read_tokens,
      event.cache_write_tokens,
      event.reasoning_tokens,
      event.tool_calls,
    ];
    const timing = start
      ? event.outcome === undefined &&
        event.duration_ms === undefined &&
        event.status === undefined &&
        event.request_bytes === undefined &&
        event.response_bytes === undefined &&
        usageFields.every((value) => value === undefined)
      : event.outcome !== undefined && event.duration_ms !== undefined;
    if (!timing) return false;
    if (
      (event.cache_read_tokens ?? 0) + (event.cache_write_tokens ?? 0) >
        (event.input_tokens ?? Number.MAX_SAFE_INTEGER) ||
      (event.reasoning_tokens ?? 0) > (event.output_tokens ?? Number.MAX_SAFE_INTEGER)
    )
      return false;
    switch (event.kind) {
      case "tool":
        return (
          event.tool_code !== undefined &&
          event.method === undefined &&
          event.destination_class === undefined &&
          event.status === undefined &&
          event.request_bytes === undefined &&
          event.response_bytes === undefined &&
          event.provider === undefined &&
          event.model === undefined &&
          usageFields.every((value) => value === undefined)
        );
      case "http":
        return (
          event.method !== undefined &&
          event.destination_class !== undefined &&
          event.tool_code === undefined &&
          event.provider === undefined &&
          event.model === undefined &&
          usageFields.every((value) => value === undefined)
        );
      case "inference":
        return (
          event.provider !== undefined &&
          event.model !== undefined &&
          event.tool_code === undefined &&
          event.method === undefined &&
          event.destination_class === undefined &&
          event.status === undefined &&
          event.request_bytes === undefined &&
          event.response_bytes === undefined
        );
    }
  }, "Invalid activity fields");

export type ActivityRecord = z.output<typeof activityEventSchema>;

/** Strip values that must never appear in the optional diagnostic stream. */
export function redactVisibleText(value: string) {
  let clean = "";
  for (const character of value.replaceAll(/\r\n?/g, "\n")) {
    const code = character.codePointAt(0) ?? 0;
    if ((code < 32 && character !== "\n" && character !== "\t") || code === 127) continue;
    clean += character;
  }
  return clean
    .replaceAll(/flag\{[0-9a-fA-F]{16,}\}/g, "[redacted]")
    .replaceAll(/\b(?:ra_[0-9a-f]{64}|rc_[0-9a-f]{64}|ain1_[A-Za-z0-9_-]{43})\b/g, "[redacted]")
    .replaceAll(/\b[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\b/g, (candidate) =>
      candidate.split(".").length === 3 &&
      candidate.length > 40 &&
      candidate.split(".").every((part) => /^[A-Za-z0-9_-]{8,}$/.test(part))
        ? "[redacted]"
        : candidate,
    );
}

export function visibleChunks(value: string, size = 512) {
  const clean = redactVisibleText(value).trim();
  if (!clean) return [];
  const encoder = new TextEncoder();
  const chunks: string[] = [];
  let current = "";
  let bytes = 0;
  for (const character of clean) {
    const length = encoder.encode(character).byteLength;
    if (bytes + length > size && current) {
      chunks.push(current);
      current = "";
      bytes = 0;
    }
    current += character;
    bytes += length;
  }
  if (current) chunks.push(current);
  return chunks;
}
