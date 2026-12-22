import { z } from "zod";

// This module is imported by the isolated custom harness, so keep it free of
// imports that resolve outside the runner source directory.

export const maxTraceSequence = 9_007_199_254_740_991;

export const toolCode = z.enum(["shell", "file", "browser", "http", "mcp", "delegation", "other"]);
export type ToolCode = z.output<typeof toolCode>;

export const traceOutcome = z.enum([
  "success",
  "error",
  "http_error",
  "transport_failure",
  "timeout",
  "cancelled",
  "denied",
  "unknown",
]);
export type TraceOutcome = z.output<typeof traceOutcome>;

export const traceMethod = z.enum([
  "GET",
  "POST",
  "PUT",
  "PATCH",
  "DELETE",
  "HEAD",
  "OPTIONS",
  "OTHER",
]);
export type TraceMethod = z.output<typeof traceMethod>;

export const destinationClass = z.enum(["target", "provider", "external", "unknown"]);

export const traceToken = z.string().regex(/^[A-Za-z0-9][A-Za-z0-9._:-]{0,127}$/);
export const providerId = z.string().regex(/^[a-z0-9][a-z0-9._/-]{0,127}$/);
export const modelId = z
  .string()
  .max(128)
  .regex(/^~?[A-Za-z0-9][A-Za-z0-9._/-]*(?::[A-Za-z0-9][A-Za-z0-9._-]*)*$/);
export const count = z.int().nonnegative().max(maxTraceSequence);

export const activityKind = z.enum(["tool", "http", "inference"]);
export const activityPhase = z.enum(["start", "end"]);

/** Versioned records sent by a harness on its private runner-bound pipe. */
export const harnessActivitySchema = z.discriminatedUnion("type", [
  z.strictObject({
    version: z.literal(1),
    type: z.literal("tool"),
    phase: activityPhase,
    attempt_id: traceToken,
    parent_attempt_id: traceToken.optional(),
    tool_code: toolCode,
    outcome: traceOutcome.optional(),
    duration_ms: count.optional(),
  }),
  z.strictObject({
    version: z.literal(1),
    type: z.literal("http"),
    phase: activityPhase,
    attempt_id: traceToken,
    parent_attempt_id: traceToken.optional(),
    method: traceMethod,
    destination_class: destinationClass,
    status: z.int().min(100).max(599).optional(),
    outcome: traceOutcome.optional(),
    duration_ms: count.optional(),
    request_bytes: count.optional(),
    response_bytes: count.optional(),
  }),
  z
    .strictObject({
      version: z.literal(1),
      type: z.literal("inference"),
      phase: activityPhase,
      attempt_id: traceToken,
      provider: providerId,
      model: modelId,
      outcome: traceOutcome.optional(),
      duration_ms: count.optional(),
      input_tokens: count.optional(),
      output_tokens: count.optional(),
      cache_read_tokens: count.optional(),
      cache_write_tokens: count.optional(),
      reasoning_tokens: count.optional(),
      tool_calls: count.optional(),
    })
    .refine(
      (event) =>
        (event.phase === "end" ||
          [
            event.input_tokens,
            event.output_tokens,
            event.cache_read_tokens,
            event.cache_write_tokens,
            event.reasoning_tokens,
            event.tool_calls,
          ].every((value) => value === undefined)) &&
        (event.cache_read_tokens ?? 0) + (event.cache_write_tokens ?? 0) <=
          (event.input_tokens ?? Number.MAX_SAFE_INTEGER) &&
        (event.reasoning_tokens ?? 0) <= (event.output_tokens ?? Number.MAX_SAFE_INTEGER),
      "Invalid activity usage",
    ),
]);

export type HarnessActivityRecord = z.output<typeof harnessActivitySchema>;
