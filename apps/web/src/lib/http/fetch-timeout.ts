export type Fetcher = (input: RequestInfo | URL, init?: RequestInit) => Promise<Response>;

/** Add a deadline without discarding cancellation supplied by the caller. */
export function withFetchTimeout(fetcher: Fetcher, timeoutMilliseconds: number): Fetcher {
  return async (input, init) => {
    const timeout = AbortSignal.timeout(timeoutMilliseconds);
    const signal = init?.signal ? AbortSignal.any([init.signal, timeout]) : timeout;
    return fetcher(input, { ...init, signal });
  };
}
