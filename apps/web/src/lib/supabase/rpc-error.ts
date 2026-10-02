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

export function throwPublicRpcError(
  message: string,
  error: { readonly code: string; readonly message: string },
): never {
  throw new PublicRpcError(message, error.code, error.message, error);
}
import type { PostgrestError } from "@supabase/supabase-js";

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
