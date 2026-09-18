import { z } from "astro/zod";
import { taskProgressSchema, type TaskProgress } from "../progress/assignment-progress";
import type { CourseOfferingKey } from "../learning/identifiers";
import { routes } from "../routes";
import type { ChallengeSubmission } from "./submission";

export interface ChallengeResult {
  isCorrect: boolean;
  message: string;
  progress: TaskProgress;
}

export type ChallengeFetcher = (input: RequestInfo | URL, init?: RequestInit) => Promise<Response>;

const progressResponseSchema = z.object({ progress: taskProgressSchema });
const challengeResponseSchema = z.object({
  isCorrect: z.boolean(),
  message: z.string(),
  progress: taskProgressSchema,
});

async function parseResponse<T>(response: Response, schema: z.ZodType<T>): Promise<T | null> {
  if (!response.ok) return null;
  try {
    const parsed = schema.safeParse(await response.json());
    return parsed.success ? parsed.data : null;
  } catch {
    return null;
  }
}

export function createIdempotencyKey(): string {
  return `challenge-${globalThis.crypto.randomUUID()}`;
}

export async function loadChallengeProgress(
  offeringKey: CourseOfferingKey,
  taskId: string,
  fetcher: ChallengeFetcher = globalThis.fetch,
): Promise<TaskProgress | null> {
  try {
    const url = `${routes.courseChallenge.path({ offeringKey })}?taskId=${encodeURIComponent(taskId)}`;
    const response = await fetcher(url, {
      credentials: "same-origin",
      headers: { Accept: "application/json" },
      method: "GET",
    });
    const body = await parseResponse(response, progressResponseSchema);
    return body?.progress ?? null;
  } catch {
    return null;
  }
}

export async function submitChallenge(
  offeringKey: CourseOfferingKey,
  submission: ChallengeSubmission,
  fetcher: ChallengeFetcher = globalThis.fetch,
): Promise<ChallengeResult | null> {
  try {
    const response = await fetcher(routes.courseChallenge.path({ offeringKey }), {
      body: JSON.stringify(submission),
      credentials: "same-origin",
      headers: { "Content-Type": "application/json" },
      method: "POST",
    });
    return parseResponse(response, challengeResponseSchema);
  } catch {
    return null;
  }
}
