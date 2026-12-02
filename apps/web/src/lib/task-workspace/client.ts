import type { z } from "astro/zod";
import type { CourseRouteKey } from "../learning/identifiers";
import type { Fetcher } from "../http/fetch-timeout";
import { requestJson, type RequestOutcome } from "../http/json-request";
import { routes } from "../routes";
import {
  taskWorkspaceResponseSchema,
  taskWorkspaceAnswerResponseSchema,
  ingressTicketResponseSchema,
  type TaskWorkspaceAnswerResponse,
  type TaskWorkspaceResponse,
  type IngressTicket,
} from "./contract";

export type InstanceAction = "stop" | "restart";

const ticketSchema = ingressTicketResponseSchema.transform(({ ticket }) => ticket);

function parseWith<T>(schema: z.ZodType<T>): (body: unknown) => T {
  return (body) => schema.parse(body);
}

function mutate<T>(
  courseRouteKey: CourseRouteKey,
  schema: z.ZodType<T>,
  body: Readonly<Record<string, unknown>>,
  fetcher?: Fetcher,
): Promise<RequestOutcome<T>> {
  return requestJson(routes.courseTaskWorkspace.path({ courseRouteKey }), parseWith(schema), {
    body,
    ...(fetcher ? { fetcher } : {}),
  });
}

export function loadTaskWorkspace(
  courseRouteKey: CourseRouteKey,
  taskKey: string,
  fetcher?: Fetcher,
): Promise<RequestOutcome<TaskWorkspaceResponse>> {
  const endpoint = routes.courseTaskWorkspace.path({ courseRouteKey });
  return requestJson(
    `${endpoint}?taskKey=${encodeURIComponent(taskKey)}`,
    parseWith(taskWorkspaceResponseSchema),
    fetcher ? { fetcher } : {},
  );
}

export function createWorkspaceIdempotencyKey(): string {
  return `workspace-${globalThis.crypto.randomUUID()}`;
}

export function createWorkspaceAnswerIdempotencyKey(): string {
  return `answer-${globalThis.crypto.randomUUID()}`;
}

export function submitTaskWorkspaceAnswer(
  courseRouteKey: CourseRouteKey,
  taskKey: string,
  stageKey: string,
  value: string,
  idempotencyKey: string,
  fetcher?: Fetcher,
): Promise<RequestOutcome<TaskWorkspaceAnswerResponse>> {
  return mutate(
    courseRouteKey,
    taskWorkspaceAnswerResponseSchema,
    { action: "submit_answer", taskKey, stageKey, value, idempotencyKey },
    fetcher,
  );
}

export function startTaskWorkspace(
  courseRouteKey: CourseRouteKey,
  taskKey: string,
  idempotencyKey: string,
  fetcher?: Fetcher,
): Promise<RequestOutcome<TaskWorkspaceResponse>> {
  return mutate(
    courseRouteKey,
    taskWorkspaceResponseSchema,
    { action: "start", taskKey, idempotencyKey },
    fetcher,
  );
}

export function controlTaskInstance(
  courseRouteKey: CourseRouteKey,
  taskKey: string,
  action: InstanceAction,
  instanceId: string,
  idempotencyKey: string,
  fetcher?: Fetcher,
): Promise<RequestOutcome<TaskWorkspaceResponse>> {
  return mutate(
    courseRouteKey,
    taskWorkspaceResponseSchema,
    { action, taskKey, instanceId, idempotencyKey },
    fetcher,
  );
}

export function revealIngressTicket(
  courseRouteKey: CourseRouteKey,
  taskKey: string,
  fetcher?: Fetcher,
): Promise<RequestOutcome<IngressTicket>> {
  return mutate(courseRouteKey, ticketSchema, { action: "reveal", taskKey }, fetcher);
}

export function rotateIngressTicket(
  courseRouteKey: CourseRouteKey,
  taskKey: string,
  expectedGeneration: number,
  fetcher?: Fetcher,
): Promise<RequestOutcome<IngressTicket>> {
  return mutate(
    courseRouteKey,
    ticketSchema,
    { action: "rotate", taskKey, expectedGeneration },
    fetcher,
  );
}
