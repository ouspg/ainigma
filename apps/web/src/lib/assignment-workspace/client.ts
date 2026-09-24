import type { z } from "astro/zod";
import type { CourseRouteKey } from "../learning/identifiers";
import { withFetchTimeout, type Fetcher } from "../http/fetch-timeout";
import { routes } from "../routes";
import {
  assignmentWorkspaceResponseSchema,
  assignmentWorkspaceAnswerResponseSchema,
  challengeTicketResponseSchema,
  type AssignmentWorkspaceAnswerResponse,
  type AssignmentWorkspaceResponse,
  type ChallengeTicket,
} from "./contract";

type ConnectionFetcher = Fetcher;

/**
 * Outcome of a workspace mutation. Requests that the database throttles through
 * `private.consume_assignment_request_limit` answer 429, which is a wait rather than a
 * broken workspace, so callers can say what happened instead of failing silently.
 */
export type WorkspaceMutationOutcome<T> =
  | { readonly status: "ok"; readonly value: T }
  | { readonly status: "rate_limited" }
  | { readonly status: "unavailable" };

async function parseMutation<T>(
  response: Response,
  schema: z.ZodType<T>,
): Promise<WorkspaceMutationOutcome<T>> {
  if (response.status === 429) return { status: "rate_limited" };
  if (!response.ok) return { status: "unavailable" };
  try {
    const parsed = schema.safeParse(await response.json());
    return parsed.success ? { status: "ok", value: parsed.data } : { status: "unavailable" };
  } catch {
    return { status: "unavailable" };
  }
}

async function parseResponse<T>(response: Response, schema: z.ZodType<T>): Promise<T | null> {
  if (!response.ok) return null;
  try {
    const parsed = schema.safeParse(await response.json());
    return parsed.success ? parsed.data : null;
  } catch {
    return null;
  }
}

export async function loadAssignmentWorkspace(
  courseRouteKey: CourseRouteKey,
  assignmentKey: string,
  fetcher: ConnectionFetcher = globalThis.fetch,
): Promise<AssignmentWorkspaceResponse | null> {
  try {
    const endpoint = routes.courseAssignmentWorkspace.path({ courseRouteKey });
    const response = await withFetchTimeout(fetcher, 15_000)(
      `${endpoint}?assignmentKey=${encodeURIComponent(assignmentKey)}`,
      {
        credentials: "same-origin",
        headers: { Accept: "application/json" },
        method: "GET",
      },
    );
    const result = await parseResponse(response, assignmentWorkspaceResponseSchema);
    return result ?? null;
  } catch {
    return null;
  }
}

export function createWorkspaceIdempotencyKey(): string {
  return `workspace-${globalThis.crypto.randomUUID()}`;
}

export function createWorkspaceAnswerIdempotencyKey(): string {
  return `answer-${globalThis.crypto.randomUUID()}`;
}

export async function submitAssignmentWorkspaceAnswer(
  courseRouteKey: CourseRouteKey,
  assignmentKey: string,
  subpartKey: string,
  value: string,
  idempotencyKey: string,
  fetcher: ConnectionFetcher = globalThis.fetch,
): Promise<WorkspaceMutationOutcome<AssignmentWorkspaceAnswerResponse>> {
  try {
    const response = await withFetchTimeout(fetcher, 15_000)(
      routes.courseAssignmentWorkspace.path({ courseRouteKey }),
      {
        body: JSON.stringify({
          action: "submit_answer",
          assignmentKey,
          subpartKey,
          value,
          idempotencyKey,
        }),
        credentials: "same-origin",
        headers: { "Content-Type": "application/json" },
        method: "POST",
      },
    );
    return parseMutation(response, assignmentWorkspaceAnswerResponseSchema);
  } catch {
    return { status: "unavailable" };
  }
}

export async function startAssignmentWorkspace(
  courseRouteKey: CourseRouteKey,
  assignmentKey: string,
  idempotencyKey: string,
  fetcher: ConnectionFetcher = globalThis.fetch,
): Promise<WorkspaceMutationOutcome<AssignmentWorkspaceResponse>> {
  try {
    const response = await withFetchTimeout(fetcher, 15_000)(
      routes.courseAssignmentWorkspace.path({ courseRouteKey }),
      {
        body: JSON.stringify({
          action: "start",
          assignmentKey,
          idempotencyKey,
        }),
        credentials: "same-origin",
        headers: { "Content-Type": "application/json" },
        method: "POST",
      },
    );
    return parseMutation(response, assignmentWorkspaceResponseSchema);
  } catch {
    return { status: "unavailable" };
  }
}

export async function controlAssignmentInstance(
  courseRouteKey: CourseRouteKey,
  assignmentKey: string,
  action: "stop" | "restart",
  instanceId: string,
  idempotencyKey: string,
  fetcher: ConnectionFetcher = globalThis.fetch,
): Promise<AssignmentWorkspaceResponse | null> {
  try {
    const response = await withFetchTimeout(fetcher, 15_000)(
      routes.courseAssignmentWorkspace.path({ courseRouteKey }),
      {
        body: JSON.stringify({
          action,
          assignmentKey,
          instanceId,
          idempotencyKey,
        }),
        credentials: "same-origin",
        headers: { "Content-Type": "application/json" },
        method: "POST",
      },
    );
    return parseResponse(response, assignmentWorkspaceResponseSchema);
  } catch {
    return null;
  }
}

async function ticketMutation(
  courseRouteKey: CourseRouteKey,
  body: Readonly<Record<string, unknown>>,
  fetcher: ConnectionFetcher,
): Promise<ChallengeTicket | null> {
  try {
    const response = await withFetchTimeout(fetcher, 15_000)(
      routes.courseAssignmentWorkspace.path({ courseRouteKey }),
      {
        body: JSON.stringify(body),
        credentials: "same-origin",
        headers: { "Content-Type": "application/json" },
        method: "POST",
      },
    );
    const result = await parseResponse(response, challengeTicketResponseSchema);
    return result?.ticket ?? null;
  } catch {
    return null;
  }
}

export function revealChallengeTicket(
  courseRouteKey: CourseRouteKey,
  assignmentKey: string,
  fetcher: ConnectionFetcher = globalThis.fetch,
): Promise<ChallengeTicket | null> {
  return ticketMutation(courseRouteKey, { action: "reveal", assignmentKey }, fetcher);
}

export function rotateChallengeTicket(
  courseRouteKey: CourseRouteKey,
  assignmentKey: string,
  expectedGeneration: number,
  fetcher: ConnectionFetcher = globalThis.fetch,
): Promise<ChallengeTicket | null> {
  return ticketMutation(
    courseRouteKey,
    { action: "rotate", assignmentKey, expectedGeneration },
    fetcher,
  );
}
