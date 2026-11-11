import type { APIContext } from "astro";
import { rpcError } from "../supabase/rpc";

type LogLevel = "info" | "warn" | "error";

/**
 * Only scalar values are accepted, so an error object, a request, or a token-bearing
 * structure cannot reach the log by accident. Errors go through `errorFields`.
 */
export type LogFields = Readonly<Record<string, string | number | boolean | null | undefined>>;

/** Bounded protocol identifiers exclude free text, URLs, and token encodings. */
export function safeProtocolCode(value: string | null | undefined): string | undefined {
  return value && /^[a-z][a-z0-9_]{0,63}$/i.test(value) ? value : undefined;
}

export function errorFields(error: unknown): LogFields {
  const failure = rpcError(error);
  return {
    error_type: error instanceof Error ? safeProtocolCode(error.name) : "RpcError",
    rpc_code: safeProtocolCode(failure?.code),
    rpc_message: safeProtocolCode(failure?.message),
  };
}

/** The one server log sink: a stable event name, the request's trace ID, and bounded fields. */
export function logEvent(
  context: Pick<APIContext, "locals">,
  level: LogLevel,
  event: string,
  fields: LogFields = {},
): void {
  console[level]("[ainigma]", { event, trace_id: context.locals.traceId, ...fields });
}

export function logOperationError(
  context: Pick<APIContext, "locals">,
  event: string,
  error: unknown,
): void {
  logEvent(context, "error", event, errorFields(error));
}
