import { z } from "astro/zod";
import type { CourseRouteKey } from "../learning/identifiers";
import {
  assignmentProgressSchema,
  type AssignmentProgress,
} from "../progress/assignment-progress-contract";
import { routes } from "../routes";
import type { ChallengeSubmission } from "./submission";
import { withFetchTimeout, type Fetcher } from "../http/fetch-timeout";

export interface ChallengeResult {
  isCorrect: boolean;
  message: string;
  progress: AssignmentProgress;
}

export type ChallengeFetcher = Fetcher;

const progressResponseSchema = z.object({ progress: assignmentProgressSchema });
const challengeResponseSchema = z.object({
  isCorrect: z.boolean(),
  message: z.string(),
  progress: assignmentProgressSchema,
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
  courseRouteKey: CourseRouteKey,
  assignmentKey: string,
  fetcher: ChallengeFetcher = globalThis.fetch,
): Promise<AssignmentProgress | null> {
  try {
    const url = `${routes.courseChallenge.path({ courseRouteKey })}?assignmentKey=${encodeURIComponent(assignmentKey)}`;
    const response = await withFetchTimeout(fetcher, 15_000)(url, {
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
  courseRouteKey: CourseRouteKey,
  submission: ChallengeSubmission,
  fetcher: ChallengeFetcher = globalThis.fetch,
): Promise<ChallengeResult | null> {
  try {
    const response = await withFetchTimeout(fetcher, 15_000)(
      routes.courseChallenge.path({ courseRouteKey }),
      {
        body: JSON.stringify(submission),
        credentials: "same-origin",
        headers: { "Content-Type": "application/json" },
        method: "POST",
      },
    );
    return parseResponse(response, challengeResponseSchema);
  } catch {
    return null;
  }
}
