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
