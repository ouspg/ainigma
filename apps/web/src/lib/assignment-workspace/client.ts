import type { z } from "astro/zod";
import type { CourseRouteKey } from "../learning/identifiers";
import type { Fetcher } from "../http/fetch-timeout";
import { requestJson, type RequestOutcome } from "../http/json-request";
import { routes } from "../routes";
import {
  assignmentWorkspaceResponseSchema,
  assignmentWorkspaceAnswerResponseSchema,
  challengeTicketResponseSchema,
  type AssignmentWorkspaceAnswerResponse,
  type AssignmentWorkspaceResponse,
  type ChallengeTicket,
} from "./contract";

export type InstanceAction = "stop" | "restart";

const ticketSchema = challengeTicketResponseSchema.transform(({ ticket }) => ticket);

function parseWith<T>(schema: z.ZodType<T>): (body: unknown) => T {
  return (body) => schema.parse(body);
}

function mutate<T>(
  courseRouteKey: CourseRouteKey,
  schema: z.ZodType<T>,
  body: Readonly<Record<string, unknown>>,
  fetcher?: Fetcher,
): Promise<RequestOutcome<T>> {
  return requestJson(routes.courseAssignmentWorkspace.path({ courseRouteKey }), parseWith(schema), {
    body,
    ...(fetcher ? { fetcher } : {}),
  });
}

export function loadAssignmentWorkspace(
  courseRouteKey: CourseRouteKey,
  assignmentKey: string,
  fetcher?: Fetcher,
): Promise<RequestOutcome<AssignmentWorkspaceResponse>> {
  const endpoint = routes.courseAssignmentWorkspace.path({ courseRouteKey });
  return requestJson(
    `${endpoint}?assignmentKey=${encodeURIComponent(assignmentKey)}`,
    parseWith(assignmentWorkspaceResponseSchema),
    fetcher ? { fetcher } : {},
  );
}

export function createWorkspaceIdempotencyKey(): string {
  return `workspace-${globalThis.crypto.randomUUID()}`;
}

export function createWorkspaceAnswerIdempotencyKey(): string {
  return `answer-${globalThis.crypto.randomUUID()}`;
}

export function submitAssignmentWorkspaceAnswer(
  courseRouteKey: CourseRouteKey,
  assignmentKey: string,
  subpartKey: string,
  value: string,
  idempotencyKey: string,
  fetcher?: Fetcher,
): Promise<RequestOutcome<AssignmentWorkspaceAnswerResponse>> {
  return mutate(
    courseRouteKey,
    assignmentWorkspaceAnswerResponseSchema,
    { action: "submit_answer", assignmentKey, subpartKey, value, idempotencyKey },
    fetcher,
  );
}

export function startAssignmentWorkspace(
  courseRouteKey: CourseRouteKey,
  assignmentKey: string,
  idempotencyKey: string,
  fetcher?: Fetcher,
): Promise<RequestOutcome<AssignmentWorkspaceResponse>> {
  return mutate(
    courseRouteKey,
    assignmentWorkspaceResponseSchema,
    { action: "start", assignmentKey, idempotencyKey },
    fetcher,
  );
}

export function controlAssignmentInstance(
  courseRouteKey: CourseRouteKey,
  assignmentKey: string,
  action: InstanceAction,
  instanceId: string,
  idempotencyKey: string,
  fetcher?: Fetcher,
): Promise<RequestOutcome<AssignmentWorkspaceResponse>> {
  return mutate(
    courseRouteKey,
    assignmentWorkspaceResponseSchema,
    { action, assignmentKey, instanceId, idempotencyKey },
    fetcher,
  );
}

export function revealChallengeTicket(
  courseRouteKey: CourseRouteKey,
  assignmentKey: string,
  fetcher?: Fetcher,
): Promise<RequestOutcome<ChallengeTicket>> {
  return mutate(courseRouteKey, ticketSchema, { action: "reveal", assignmentKey }, fetcher);
}

export function rotateChallengeTicket(
  courseRouteKey: CourseRouteKey,
  assignmentKey: string,
  expectedGeneration: number,
  fetcher?: Fetcher,
): Promise<RequestOutcome<ChallengeTicket>> {
  return mutate(
    courseRouteKey,
    ticketSchema,
    { action: "rotate", assignmentKey, expectedGeneration },
    fetcher,
  );
}
