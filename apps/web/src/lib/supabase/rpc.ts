import type { PostgrestError } from "@supabase/supabase-js";

/**
 * The single error type for PostgREST RPC failures. `rpcCode`/`rpcMessage` carry
 * the raw database error; the display `message` is human-facing only. The raw
 * error is preserved as `cause` so `rpcError()` can normalize it downstream.
 */
export class PublicRpcError extends Error {
  constructor(
    message: string,
    readonly rpcCode: string,
    readonly rpcMessage: string,
    cause: unknown,
  ) {
    super(message, { cause });
    this.name = "PublicRpcError";
  }
}

/** Throw a normalized RPC failure, preserving the raw error as `cause`. */
export function throwRpcError(
  message: string,
  error: { readonly code: string; readonly message: string },
): never {
  throw new PublicRpcError(message, error.code, error.message, error);
}

/** Normalize raw and wrapped RPC failures without trusting arbitrary error objects. */
export function rpcError(error: unknown): Pick<PostgrestError, "code" | "message"> | null {
  const candidate = error instanceof Error ? error.cause : error;
  return typeof candidate === "object" &&
    candidate !== null &&
    "code" in candidate &&
    typeof candidate.code === "string" &&
    "message" in candidate &&
    typeof candidate.message === "string"
    ? { code: candidate.code, message: candidate.message }
    : null;
}

/** The first row of an RPC result set, or a descriptive error when the set is empty. */
export function firstRow<T>(rows: readonly T[], description: string): T {
  const first = rows[0];
  if (!first) throw new Error(`The service returned no ${description}.`);
  return first;
}

/** The single row of an RPC result set, or a descriptive error when the count differs from one. */
export function singleRow<T>(rows: readonly T[], description: string): T {
  if (rows.length !== 1) {
    throw new Error(`The service returned ${rows.length} ${description}; expected exactly one.`);
  }
  // The length check above guarantees exactly one element.
  return rows[0]!;
}
