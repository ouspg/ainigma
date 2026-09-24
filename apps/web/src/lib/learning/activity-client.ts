import { isCourseOfferingKey, isCourseDefinitionKey } from "./identifiers";
import type { LearningActivitySnapshot } from "./repository";
import { routes } from "../routes";

const assignmentActivityKinds = new Set([
  "artifact_ready",
  "instance_ready",
  "assignment_completed",
]);
const assignmentKeyPattern = /^[a-z][a-z0-9_-]{2,127}$/;
const uuidPattern = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const userTopicPattern = /^user:[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

export interface ActivityRealtimeSession {
  readonly accessToken: string;
  readonly expiresAt: number;
  readonly publishableKey: string;
  readonly realtimeUrl: string;
  readonly topic: string;
}

function isRecord(value: unknown): value is Record<string, unknown> {
  return value !== null && typeof value === "object" && !Array.isArray(value);
}

function isPositiveSafeInteger(value: unknown): value is number {
  return typeof value === "number" && Number.isSafeInteger(value) && value > 0;
}

function parseActivitySnapshot(value: unknown): LearningActivitySnapshot {
  if (!isRecord(value)) throw new Error("Activity endpoint returned an invalid event.");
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
    throw new Error("Activity endpoint returned an invalid event.");
  }

  if (kind === "repository_ready" || kind === "course_access_granted") {
    if (assignmentId !== null || assignmentKey !== null) {
      throw new Error("Activity endpoint returned an invalid event.");
    }
    return {
      eventId,
      offeringKey,
      courseDefinitionKey,
      assignmentId: null,
      assignmentKey: null,
      kind,
      occurredAt,
      isCleared,
    };
  }

  if (
    !assignmentActivityKinds.has(kind) ||
    typeof assignmentId !== "string" ||
    !uuidPattern.test(assignmentId) ||
    typeof assignmentKey !== "string" ||
    !assignmentKeyPattern.test(assignmentKey)
  ) {
    throw new Error("Activity endpoint returned an invalid event.");
  }

  return {
    eventId,
    offeringKey,
    courseDefinitionKey,
    assignmentId,
    assignmentKey,
    kind: kind as "artifact_ready" | "instance_ready" | "assignment_completed",
    occurredAt,
    isCleared,
  };
}

async function requestJson(path: string, init?: RequestInit): Promise<unknown> {
  const headers = new Headers(init?.headers);
  headers.set("Accept", "application/json");
  const response = await fetch(path, {
    ...init,
    credentials: "same-origin",
    headers,
    signal: AbortSignal.timeout(10_000),
  });
  if (!response.ok) throw new Error(`Activity endpoint failed with status ${response.status}.`);
  return response.json() as Promise<unknown>;
}

function jsonPost(body: Readonly<Record<string, unknown>>): RequestInit {
  return {
    method: "POST",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify(body),
  };
}

export async function loadActivityFeed(): Promise<LearningActivitySnapshot[]> {
  const data = await requestJson(routes.activityFeed.path());
  if (!isRecord(data) || !Array.isArray(data.activity)) {
    throw new Error("Activity endpoint returned an invalid response.");
  }
  return data.activity.map(parseActivitySnapshot);
}

export async function clearActivityFeed(throughEventId: number): Promise<number> {
  if (!isPositiveSafeInteger(throughEventId)) throw new Error("Invalid activity cursor.");
  const data = await requestJson(
    routes.activityClear.path(),
    jsonPost({ eventId: throughEventId }),
  );
  if (!isRecord(data) || !isPositiveSafeInteger(data.clearedThroughEventId)) {
    throw new Error("Activity clear endpoint returned an invalid response.");
  }
  return data.clearedThroughEventId;
}

export async function loadActivityRealtimeSession(): Promise<ActivityRealtimeSession> {
  const data = await requestJson(routes.activityRealtimeSession.path(), jsonPost({}));
  if (
    !isRecord(data) ||
    typeof data.accessToken !== "string" ||
    data.accessToken.length === 0 ||
    typeof data.expiresAt !== "number" ||
    !Number.isSafeInteger(data.expiresAt) ||
    data.expiresAt < 0 ||
    typeof data.publishableKey !== "string" ||
    data.publishableKey.length === 0 ||
    typeof data.realtimeUrl !== "string" ||
    typeof data.topic !== "string" ||
    !userTopicPattern.test(data.topic)
  ) {
    throw new Error("Realtime session endpoint returned an invalid response.");
  }

  const realtimeUrl = new URL(data.realtimeUrl);
  if (!new Set(["http:", "https:"]).has(realtimeUrl.protocol)) {
    throw new Error("Realtime session endpoint returned an invalid URL.");
  }

  return {
    accessToken: data.accessToken,
    expiresAt: data.expiresAt,
    publishableKey: data.publishableKey,
    realtimeUrl: realtimeUrl.href,
    topic: data.topic,
  };
}
