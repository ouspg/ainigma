import { requestJson, type RequestOutcome } from "../http/json-request";
import { routes } from "../routes";
import { isAssignmentKey, isCourseDefinitionKey, isCourseOfferingKey } from "./identifiers";
import type { LearningActivitySnapshot } from "./repository";

// ActivityCenter hydrates on every participant page, so these guards are hand-written
// rather than zod schemas: zod would add about 25 KB gzip to each of those pages.
const assignmentActivityKinds = new Set([
  "artifact_ready",
  "instance_ready",
  "assignment_completed",
]);
const uuidPattern = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const userTopicPattern = /^user:[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

export interface ActivityRealtimeSession {
  readonly accessToken: string;
  readonly expiresAt: number;
  readonly publishableKey: string;
  readonly realtimeUrl: string;
  readonly topic: string;
}

function invalid(): never {
  throw new Error("Activity endpoint returned an invalid response.");
}

function isRecord(value: unknown): value is Record<string, unknown> {
  return value !== null && typeof value === "object" && !Array.isArray(value);
}

function isPositiveSafeInteger(value: unknown): value is number {
  return typeof value === "number" && Number.isSafeInteger(value) && value > 0;
}

function parseActivitySnapshot(value: unknown): LearningActivitySnapshot {
  if (!isRecord(value)) return invalid();
  const {
    assignmentId,
    assignmentKey,
    eventId,
    isCleared,
    kind,
    occurredAt,
    offeringKey,
    courseDefinitionKey,
  } = value;
  if (
    !isPositiveSafeInteger(eventId) ||
    typeof offeringKey !== "string" ||
    !isCourseOfferingKey(offeringKey) ||
    typeof courseDefinitionKey !== "string" ||
    !isCourseDefinitionKey(courseDefinitionKey) ||
    typeof kind !== "string" ||
    typeof occurredAt !== "string" ||
    !Number.isFinite(Date.parse(occurredAt)) ||
    typeof isCleared !== "boolean"
  ) {
    return invalid();
  }
  const base = { eventId, offeringKey, courseDefinitionKey, occurredAt, isCleared };

  if (kind === "repository_ready" || kind === "offering_access_granted") {
    if (assignmentId !== null || assignmentKey !== null) return invalid();
    return { ...base, assignmentId: null, assignmentKey: null, kind };
  }
  if (
    !assignmentActivityKinds.has(kind) ||
    typeof assignmentId !== "string" ||
    !uuidPattern.test(assignmentId) ||
    typeof assignmentKey !== "string" ||
    !isAssignmentKey(assignmentKey)
  ) {
    return invalid();
  }
  return {
    ...base,
    assignmentId,
    assignmentKey,
    kind: kind as "artifact_ready" | "instance_ready" | "assignment_completed",
  };
}

function parseActivityFeed(body: unknown): LearningActivitySnapshot[] {
  return isRecord(body) && Array.isArray(body.activity)
    ? body.activity.map(parseActivitySnapshot)
    : invalid();
}

function parseClearedThrough(body: unknown): number {
  return isRecord(body) && isPositiveSafeInteger(body.clearedThroughEventId)
    ? body.clearedThroughEventId
    : invalid();
}

function parseRealtimeSession(body: unknown): ActivityRealtimeSession {
  if (
    !isRecord(body) ||
    typeof body.accessToken !== "string" ||
    body.accessToken.length === 0 ||
    typeof body.expiresAt !== "number" ||
    !Number.isSafeInteger(body.expiresAt) ||
    body.expiresAt < 0 ||
    typeof body.publishableKey !== "string" ||
    body.publishableKey.length === 0 ||
    typeof body.realtimeUrl !== "string" ||
    typeof body.topic !== "string" ||
    !userTopicPattern.test(body.topic)
  ) {
    return invalid();
  }
  const realtimeUrl = new URL(body.realtimeUrl);
  if (realtimeUrl.protocol !== "http:" && realtimeUrl.protocol !== "https:") return invalid();
  return {
    accessToken: body.accessToken,
    expiresAt: body.expiresAt,
    publishableKey: body.publishableKey,
    realtimeUrl: realtimeUrl.href,
    topic: body.topic,
  };
}

export function loadActivityFeed(): Promise<RequestOutcome<LearningActivitySnapshot[]>> {
  return requestJson(routes.activityFeed.path(), parseActivityFeed);
}

/** Resolves to the event ID the server cleared through. */
export function clearActivityFeed(throughEventId: number): Promise<RequestOutcome<number>> {
  return requestJson(routes.activityClear.path(), parseClearedThrough, {
    body: { eventId: throughEventId },
  });
}

export function loadActivityRealtimeSession(): Promise<RequestOutcome<ActivityRealtimeSession>> {
  return requestJson(routes.activityRealtimeSession.path(), parseRealtimeSession, { body: {} });
}
