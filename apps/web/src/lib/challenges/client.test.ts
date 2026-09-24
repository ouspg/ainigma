import { describe, expect, it } from "vite-plus/test";
import { parseCourseRouteKey } from "../learning/identifiers";
import { loadChallengeProgress, submitChallenge } from "./client";

const courseRouteKey = parseCourseRouteKey("test-course-a-local");
const assignmentKey = "packet-triage";
const progress = {
  assignmentId: "70000000-0000-4000-8000-000000000001",
  assignmentKey,
  assignmentVersion: "1.0.0",
  completedSteps: ["unusual-exchange"],
  answerSubparts: ["application-protocol"],
  effectiveDeadline: null,
  generationLocked: false,
  status: "in-progress" as const,
};

function jsonResponse(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { "Content-Type": "application/json" },
  });
}

describe("challenge API client", () => {
  it("stays pending while the progress request is loading", async () => {
    let resolveResponse: (response: Response) => void = () => {};
    let settled = false;
    const request = loadChallengeProgress(
      courseRouteKey,
      assignmentKey,
      () =>
        new Promise<Response>((resolve) => {
          resolveResponse = resolve;
        }),
    );
    void request.then(() => {
      settled = true;
    });

    await Promise.resolve();
    expect(settled).toBe(false);

    resolveResponse(jsonResponse({ progress }));
    await expect(request).resolves.toEqual(progress);
  });

  it("turns a lost network connection into an unavailable result", async () => {
    await expect(
      loadChallengeProgress(courseRouteKey, assignmentKey, async () => {
        throw new TypeError("network offline");
      }),
    ).resolves.toBeNull();
  });

  it("turns an API error response into an unavailable result", async () => {
    await expect(
      loadChallengeProgress(courseRouteKey, assignmentKey, async () =>
        jsonResponse({ error: "activity_unavailable" }, 503),
      ),
    ).resolves.toBeNull();
  });

  it("sends the idempotency key and maps a verified submission", async () => {
    let requestedUrl = "";
    let requestedBody = "";
    const result = await submitChallenge(
      courseRouteKey,
      {
        type: "step",
        assignmentKey,
        stepId: "application-protocol",
        value: "dns",
        idempotencyKey: "challenge-test-0001",
      },
      async (input, init) => {
        if (typeof input === "string") {
          requestedUrl = input;
        } else if (input instanceof URL) {
          requestedUrl = input.href;
        } else {
          requestedUrl = input.url;
        }
        if (typeof init?.body !== "string") throw new Error("Expected a JSON request body");
        requestedBody = init.body;
        return jsonResponse({ isCorrect: true, message: "Verified.", progress });
      },
    );

    expect(requestedUrl).toBe("/api/courses/test-course-a-local/challenge");
    expect(JSON.parse(requestedBody)).toMatchObject({
      idempotencyKey: "challenge-test-0001",
      value: "dns",
    });
    expect(result).toEqual({ isCorrect: true, message: "Verified.", progress });
  });
});
