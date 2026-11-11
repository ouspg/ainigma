import { describe, expect, it } from "vite-plus/test";
import { parseCourseRouteKey } from "../learning/identifiers";
import {
  loadAssignmentWorkspace,
  revealChallengeTicket,
  rotateChallengeTicket,
  startAssignmentWorkspace,
  submitAssignmentWorkspaceAnswer,
} from "./client";
import { challengeConnectionExamples } from "./examples";

const courseRouteKey = parseCourseRouteKey("test-course-a-local");
const assignmentKey = "packet-triage";
const status = {
  assignmentId: "70000000-0000-4000-8000-000000000001",
  assignmentKey,
  instanceState: "ready" as const,
  connectionHost: "challenge.example.test",
  connectionPort: 31_337,
  challengeEnabled: true,
  maxConcurrentSessions: 2,
  remainingAdmissions: 5,
  retryAt: null,
  bucketCapacity: 3,
  refillTokens: 6,
  refillPeriodSeconds: 60,
  rollingHourLimit: 60,
  sessionDurationSeconds: 900,
  idleTimeoutSeconds: 120,
  maxInputBytes: 1_048_576,
  maxOutputBytes: 1_048_576,
  lastOutcome: null,
  lastOutcomeAt: null,
};
const ticket = {
  ticket: `ain1_${"A".repeat(43)}`,
  generation: 4,
  createdAt: "2026-09-19T10:00:00Z",
  rotatedAt: "2026-09-19T11:00:00Z",
};
const workspace = {
  assignmentId: status.assignmentId,
  assignmentKey,
  assignmentVersion: "1.0.0",
  hasInstance: true,
  state: "ready" as const,
  generationId: "70000000-0000-4000-8000-000000000002",
  instanceId: "70000000-0000-4000-8000-000000000003",
  requestedAt: "2026-09-19T09:55:00Z",
  failureCode: null,
  supportReference: null,
};

function jsonResponse(body: unknown, statusCode = 200): Response {
  return new Response(JSON.stringify(body), {
    status: statusCode,
    headers: { "Content-Type": "application/json" },
  });
}

describe("assignment workspace client", () => {
  it("loads non-secret status through the assignment-scoped endpoint", async () => {
    let requested = "";
    const result = await loadAssignmentWorkspace(courseRouteKey, assignmentKey, async (input) => {
      requested =
        typeof input === "string" ? input : input instanceof URL ? input.toString() : input.url;
      return jsonResponse({
        workspace,
        progress: {
          status: "in-progress",
          effectiveDeadline: null,
          generationLocked: false,
        },
        downloads: [],
        answers: [{ subpartKey: "answer", completed: false }],
        connection: status,
      });
    });
    expect(requested).toBe(
      "/api/courses/test-course-a-local/assignment-workspace?assignmentKey=packet-triage",
    );
    expect(result).toEqual({
      status: "ok",
      value: {
        workspace,
        progress: {
          status: "in-progress",
          effectiveDeadline: null,
          generationLocked: false,
        },
        downloads: [],
        answers: [{ subpartKey: "answer", completed: false }],
        connection: status,
      },
    });
  });

  it("starts a lab with the caller-owned idempotency key", async () => {
    let body: unknown;
    const result = await startAssignmentWorkspace(
      courseRouteKey,
      assignmentKey,
      "lab-request-0001",
      async (_input, init) => {
        if (typeof init?.body !== "string") throw new Error("expected a JSON request body");
        body = JSON.parse(init.body);
        return jsonResponse({
          workspace: { ...workspace, state: "building" },
          progress: {
            status: "in-progress",
            effectiveDeadline: null,
            generationLocked: false,
          },
          downloads: [],
          answers: [{ subpartKey: "answer", completed: false }],
          connection: null,
        });
      },
    );
    expect(body).toEqual({
      action: "start",
      assignmentKey,
      idempotencyKey: "lab-request-0001",
    });
    expect(result).toMatchObject({
      status: "ok",
      value: { workspace: { state: "building" } },
    });
  });

  it("reports a throttled start as rate limited instead of unavailable", async () => {
    const result = await startAssignmentWorkspace(
      courseRouteKey,
      assignmentKey,
      "lab-request-0002",
      async () => jsonResponse({ error: "assignment_request_rate_limited" }, 429),
    );

    expect(result).toEqual({ status: "rate_limited" });
  });

  it("reports an unreachable workspace service as unavailable", async () => {
    const result = await startAssignmentWorkspace(
      courseRouteKey,
      assignmentKey,
      "lab-request-0003",
      async () => jsonResponse({ error: "service_unavailable" }, 503),
    );

    expect(result).toEqual({ status: "unavailable" });
  });

  it("accepts completed progress even when the instance is stopped", async () => {
    const result = await loadAssignmentWorkspace(courseRouteKey, assignmentKey, async () =>
      jsonResponse({
        workspace: { ...workspace, state: "stopped" },
        progress: {
          status: "completed",
          effectiveDeadline: null,
          generationLocked: true,
        },
        downloads: [],
        answers: [{ subpartKey: "answer", completed: true }],
        connection: null,
      }),
    );
    expect(result).toMatchObject({
      status: "ok",
      value: {
        progress: { status: "completed", effectiveDeadline: null, generationLocked: true },
        workspace: { state: "stopped" },
      },
    });
  });

  it("submits one published answer subpart without a client-supplied assignment ID", async () => {
    let body: unknown;
    const result = await submitAssignmentWorkspaceAnswer(
      courseRouteKey,
      assignmentKey,
      "answer",
      "flag{candidate}",
      "answer-request-0001",
      async (_input, init) => {
        if (typeof init?.body !== "string") throw new Error("Expected a JSON request body");
        body = JSON.parse(init.body);
        return jsonResponse({
          subpartKey: "answer",
          generationId: workspace.generationId,
          verdict: "incorrect",
        });
      },
    );
    expect(body).toEqual({
      action: "submit_answer",
      assignmentKey,
      subpartKey: "answer",
      value: "flag{candidate}",
      idempotencyKey: "answer-request-0001",
    });
    expect(result).toEqual({
      status: "ok",
      value: {
        subpartKey: "answer",
        generationId: workspace.generationId,
        verdict: "incorrect",
      },
    });
  });

  it("reports a throttled answer submission as rate limited instead of unavailable", async () => {
    const result = await submitAssignmentWorkspaceAnswer(
      courseRouteKey,
      assignmentKey,
      "answer",
      "flag{candidate}",
      "answer-request-0002",
      async () => jsonResponse({ error: "assignment_request_rate_limited" }, 429),
    );

    expect(result).toEqual({ status: "rate_limited" });
  });

  it("reveals and rotates only through explicit same-origin JSON mutations", async () => {
    const bodies: unknown[] = [];
    const fetcher = async (_input: RequestInfo | URL, init?: RequestInit) => {
      if (typeof init?.body !== "string") throw new Error("expected a JSON request body");
      bodies.push(JSON.parse(init.body));
      return jsonResponse({ ticket });
    };
    await expect(revealChallengeTicket(courseRouteKey, assignmentKey, fetcher)).resolves.toEqual({
      status: "ok",
      value: ticket,
    });
    await expect(rotateChallengeTicket(courseRouteKey, assignmentKey, 4, fetcher)).resolves.toEqual(
      {
        status: "ok",
        value: ticket,
      },
    );
    expect(bodies).toEqual([
      { action: "reveal", assignmentKey },
      { action: "rotate", assignmentKey, expectedGeneration: 4 },
    ]);
  });

  it("keeps ticket material out of every generated command", () => {
    const commands = challengeConnectionExamples("challenge.example.test", 31_337);
    for (const example of commands) {
      expect(example.command).not.toContain(ticket.ticket);
      expect(example.command).toContain("AINIGMA_TICKET");
    }
  });
});
