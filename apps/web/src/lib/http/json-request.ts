import type { AppPath } from "../routes";
import { withFetchTimeout, type Fetcher } from "./fetch-timeout";

/**
 * Outcome of a browser call to one of the app's own JSON endpoints. The database
 * throttles participant mutations with 429, which is a wait rather than a broken
 * service, so callers can say which one happened. Every other failure, including
 * a response that `parse` rejects, is `unavailable`.
 */
export type RequestOutcome<T> =
  | { readonly status: "ok"; readonly value: T }
  | { readonly status: "rate_limited" }
  | { readonly status: "unavailable" };

const requestTimeoutMilliseconds = 15_000;

/**
 * GET when `body` is omitted, otherwise a same-origin JSON POST of `body`. `parse`
 * validates the response body and throws when it does not match. It is a plain
 * function so that islands without zod (such as ActivityCenter, which hydrates on
 * every participant page) do not have to ship it.
 */
export async function requestJson<T>(
  path: AppPath,
  parse: (body: unknown) => T,
  {
    body,
    fetcher = globalThis.fetch,
  }: { readonly body?: unknown; readonly fetcher?: Fetcher } = {},
): Promise<RequestOutcome<T>> {
  try {
    const response = await withFetchTimeout(fetcher, requestTimeoutMilliseconds)(path, {
      credentials: "same-origin",
      ...(body === undefined
        ? { method: "GET", headers: { Accept: "application/json" } }
        : {
            method: "POST",
            headers: { Accept: "application/json", "Content-Type": "application/json" },
            body: JSON.stringify(body),
          }),
    });
    if (response.status === 429) return { status: "rate_limited" };
    if (!response.ok) return { status: "unavailable" };
    return { status: "ok", value: parse(await response.json()) };
  } catch {
    return { status: "unavailable" };
  }
}
