import type { components } from "@ainigma/range-client";

export type Failure = components["schemas"]["Error"];
export type Binding = { signal: AbortSignal; headers: { "x-csrf-token": string } };
export type Reply<T> = {
  data?: T | undefined;
  error?: { error: Failure } | undefined;
  response: Response;
};

export const mutationForms = [
  "publish",
  "evaluation-start",
  "evaluation-save",
  "evaluation-cancel",
  "evaluation-delete",
  "compatible",
  "register",
  "issue",
  "rotate",
  "revoke",
  "disable",
  "run-cancellation",
  "run-deletion",
  "catalog-connection",
] as const;
export type Mutation = (typeof mutationForms)[number];
export type Request<T> = (proof: Binding) => Promise<Reply<T>>;
export type Read = <T>(request: Request<T>, signal: AbortSignal) => Promise<Reply<T> | undefined>;
export type Mutate = <T>(
  id: Mutation,
  request: Request<T>,
  complete: (data: T, stillOnView: boolean) => void,
  missing: string,
  uncertain?: () => void,
  failed?: (result: Reply<T> | undefined, stillOnView: boolean) => void,
) => Promise<void>;

export function apiError<T>(result: Reply<T>, missing: string) {
  switch (result.error?.error) {
    case "unauthorized":
      return "Your session could not be verified.";
    case "forbidden":
      return "Access denied for this operation.";
    case "not_found":
      return missing;
    case "conflict":
      return "The request conflicts with an existing record.";
    case "closed":
      return "This operation is closed.";
    case "invalid_input":
    case "too_large":
      return "The server rejected the entered values.";
    case "storage_full":
      return "The database disk is full. Free space on the database host before retrying.";
    case "throttled":
    case "unavailable": {
      const seconds = Number(result.response.headers.get("Retry-After"));
      const retry =
        Number.isSafeInteger(seconds) && seconds > 0
          ? ` Try again in ${seconds} seconds.`
          : " Try again later.";
      return (
        (result.error.error === "throttled"
          ? "The API is limiting requests."
          : "The API is unavailable.") + retry
      );
    }
    default:
      return "The API could not confirm the operation.";
  }
}
