import type { z } from "astro/zod";
import type { CourseOfferingKey } from "../learning/identifiers";
import { withFetchTimeout, type Fetcher } from "../http/fetch-timeout";
import { routes } from "../routes";
import {
  assignmentWorkspaceResponseSchema,
  challengeTicketResponseSchema,
  type AssignmentWorkspaceResponse,
  type ChallengeTicket,
} from "./contract";

type ConnectionFetcher = Fetcher;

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
  offeringKey: CourseOfferingKey,
  assignmentKey: string,
  fetcher: ConnectionFetcher = globalThis.fetch,
): Promise<AssignmentWorkspaceResponse | null> {
  try {
    const endpoint = routes.courseAssignmentWorkspace.path({ offeringKey });
    const response = await withFetchTimeout(fetcher, 15_000)(
      `${endpoint}?assignmentKey=${encodeURIComponent(assignmentKey)}`,
      { credentials: "same-origin", headers: { Accept: "application/json" }, method: "GET" },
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

export async function startAssignmentWorkspace(
  offeringKey: CourseOfferingKey,
  assignmentKey: string,
  idempotencyKey: string,
  fetcher: ConnectionFetcher = globalThis.fetch,
): Promise<AssignmentWorkspaceResponse | null> {
  try {
    const response = await withFetchTimeout(fetcher, 15_000)(
      routes.courseAssignmentWorkspace.path({ offeringKey }),
      {
        body: JSON.stringify({ action: "start", assignmentKey, idempotencyKey }),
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
  offeringKey: CourseOfferingKey,
  body: Readonly<Record<string, unknown>>,
  fetcher: ConnectionFetcher,
): Promise<ChallengeTicket | null> {
  try {
    const response = await withFetchTimeout(fetcher, 15_000)(
      routes.courseAssignmentWorkspace.path({ offeringKey }),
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
  offeringKey: CourseOfferingKey,
  assignmentKey: string,
  fetcher: ConnectionFetcher = globalThis.fetch,
): Promise<ChallengeTicket | null> {
  return ticketMutation(offeringKey, { action: "reveal", assignmentKey }, fetcher);
}

export function rotateChallengeTicket(
  offeringKey: CourseOfferingKey,
  assignmentKey: string,
  expectedGeneration: number,
  fetcher: ConnectionFetcher = globalThis.fetch,
): Promise<ChallengeTicket | null> {
  return ticketMutation(
    offeringKey,
    { action: "rotate", assignmentKey, expectedGeneration },
    fetcher,
  );
}
