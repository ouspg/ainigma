/**
 * Test-only workspace fixtures.
 *
 * These objects describe what each published assignment state looks like to a
 * participant. They are deliberately test code: application modules never import this
 * file, so no mocked response can reach a production bundle. Numbers mirror the
 * locally published shellcoding lab (task 1 ingress policy) so the fixtures read
 * like real data instead of placeholders.
 */
import type { Fetcher } from "../http/fetch-timeout";
import type {
  AssignmentWorkspaceAnswerResponse,
  AssignmentWorkspaceResponse,
  ChallengeTicket,
} from "./contract";

const assignmentId = "70000000-0000-4000-8000-000000000001";
const generationId = "70000000-0000-4000-8000-000000000002";
const instanceId = "70000000-0000-4000-8000-000000000003";
const assignmentKey = "shellcoding-lab3-task-1";
const requestedAt = "2026-09-24T16:20:00+00:00";
const deadline = "2026-10-08T20:59:00+00:00";

const binary: AssignmentWorkspaceResponse["downloads"][number] = {
  outputId: "70000000-0000-4000-8000-000000000004",
  outputKey: "overflow",
  downloadName: "overflow",
  mediaType: "application/octet-stream",
  digest: "1".repeat(64),
  sizeBytes: 16_384,
  href: "/api/courses/software-hardware-security-autumn-2026/assignment-downloads/overflow",
};
const source: AssignmentWorkspaceResponse["downloads"][number] = {
  outputId: "70000000-0000-4000-8000-000000000005",
  outputKey: "readme",
  downloadName: "README.md",
  mediaType: "text/markdown",
  digest: "2".repeat(64),
  sizeBytes: 1_204,
  href: "/api/courses/software-hardware-security-autumn-2026/assignment-downloads/readme",
};
const pendingAnswer = { subpartKey: "answer", completed: false };
const acceptedAnswer = { subpartKey: "answer", completed: true };

/** The connection policy of the locally published shellcoding lab. */
const connection: AssignmentWorkspaceResponse["connection"] = {
  assignmentId,
  assignmentKey,
  instanceState: "ready",
  connectionHost: "challenge.local.test",
  connectionPort: 31_337,
  challengeEnabled: true,
  maxConcurrentSessions: 1,
  remainingAdmissions: 3,
  retryAt: null,
  bucketCapacity: 3,
  refillTokens: 6,
  refillPeriodSeconds: 60,
  rollingHourLimit: 60,
  sessionDurationSeconds: 300,
  idleTimeoutSeconds: 120,
  maxInputBytes: 1_048_576,
  maxOutputBytes: 8_388_608,
  lastOutcome: null,
  lastOutcomeAt: null,
};

function workspace(
  state: AssignmentWorkspaceResponse["workspace"]["state"],
  overrides: Partial<AssignmentWorkspaceResponse["workspace"]> = {},
): AssignmentWorkspaceResponse["workspace"] {
  return {
    assignmentId,
    assignmentKey,
    assignmentVersion: "1.0.0",
    hasInstance: true,
    state,
    generationId,
    instanceId,
    requestedAt,
    failureCode: null,
    supportReference: null,
    ...overrides,
  };
}

/** Every participant-visible workspace state, keyed for the situation it describes. */
export const workspaceStates = {
  /** Nothing prepared yet: the participant sees the start action. */
  notStarted: {
    workspace: workspace("not_started", {
      hasInstance: false,
      generationId: null,
      instanceId: null,
    }),
    progress: {
      status: "not-started",
      effectiveDeadline: deadline,
      generationLocked: false,
    },
    downloads: [],
    answers: [pendingAnswer],
    connection: null,
  },
  /** The artifact builder is producing the lab files and binary. */
  buildingLabFiles: {
    workspace: workspace("building"),
    progress: {
      status: "in-progress",
      effectiveDeadline: deadline,
      generationLocked: true,
    },
    downloads: [],
    answers: [pendingAnswer],
    connection: null,
  },
  /** Files are ready but no instance capacity has accepted the reservation yet. */
  waitingForCapacity: {
    workspace: workspace("waiting_for_capacity"),
    progress: {
      status: "in-progress",
      effectiveDeadline: deadline,
      generationLocked: true,
    },
    downloads: [binary],
    answers: [pendingAnswer],
    connection: {
      ...connection,
      instanceState: "provisioning",
      connectionHost: null,
      connectionPort: null,
    },
  },
  /** The sandbox worker is provisioning the instance behind the reserved endpoint. */
  provisioning: {
    workspace: workspace("provisioning"),
    progress: {
      status: "in-progress",
      effectiveDeadline: deadline,
      generationLocked: true,
    },
    downloads: [binary],
    answers: [pendingAnswer],
    connection: {
      ...connection,
      instanceState: "provisioning",
      connectionHost: null,
      connectionPort: null,
    },
  },
  /** An artifact-only assignment: downloads and submission, no remote instance. */
  readyFiles: {
    workspace: workspace("ready", { hasInstance: false, instanceId: null }),
    progress: {
      status: "in-progress",
      effectiveDeadline: deadline,
      generationLocked: true,
    },
    downloads: [binary, source],
    answers: [pendingAnswer],
    connection: null,
  },
  /** The shellcoding lab: files, instance, ticket and connection details. */
  readyLab: {
    workspace: workspace("ready"),
    progress: {
      status: "in-progress",
      effectiveDeadline: deadline,
      generationLocked: true,
    },
    downloads: [binary],
    answers: [pendingAnswer],
    connection,
  },
  /** An accepted flag on one part while an optional part stays open. */
  partiallyAcceptedLab: {
    workspace: workspace("ready"),
    progress: {
      status: "in-progress",
      effectiveDeadline: deadline,
      generationLocked: true,
    },
    downloads: [binary],
    answers: [acceptedAnswer, { subpartKey: "optional", completed: false }],
    connection,
  },
  /** The participant requested a stop and shutdown is in progress. */
  stopping: {
    workspace: workspace("stopping"),
    progress: {
      status: "in-progress",
      effectiveDeadline: deadline,
      generationLocked: true,
    },
    downloads: [binary],
    answers: [pendingAnswer],
    connection: {
      ...connection,
      instanceState: "cleanup_pending",
      connectionHost: null,
      connectionPort: null,
    },
  },
  /** The instance stopped or expired; a new generation may be started. */
  stopped: {
    workspace: workspace("stopped"),
    progress: {
      status: "in-progress",
      effectiveDeadline: deadline,
      generationLocked: false,
    },
    downloads: [binary],
    answers: [pendingAnswer],
    connection: {
      ...connection,
      instanceState: "stopped",
      connectionHost: null,
      connectionPort: null,
    },
  },
  /** Every required subpart is accepted; optional work stays open. */
  completed: {
    workspace: workspace("ready"),
    progress: {
      status: "completed",
      effectiveDeadline: deadline,
      generationLocked: true,
    },
    downloads: [binary],
    answers: [acceptedAnswer],
    connection,
  },
  /** The artifact builder failed before any instance existed. */
  failedBuild: {
    workspace: workspace("failed", {
      hasInstance: false,
      instanceId: null,
      failureCode: "artifact_build_failed",
      supportReference: "lab-4f21",
    }),
    progress: {
      status: "in-progress",
      effectiveDeadline: deadline,
      generationLocked: false,
    },
    downloads: [],
    answers: [pendingAnswer],
    connection: null,
  },
  /** The instance could not be provisioned; the participant can retry. */
  failedProvision: {
    workspace: workspace("failed", {
      failureCode: "instance_provision_failed",
      supportReference: "lab-4f22",
    }),
    progress: {
      status: "in-progress",
      effectiveDeadline: deadline,
      generationLocked: false,
    },
    downloads: [binary],
    answers: [pendingAnswer],
    connection: {
      ...connection,
      instanceState: "stopped",
      connectionHost: null,
      connectionPort: null,
    },
  },
  /** An offering without a deadline still shows the box as unset. */
  readyLabWithoutDeadline: {
    workspace: workspace("ready"),
    progress: {
      status: "in-progress",
      effectiveDeadline: null,
      generationLocked: true,
    },
    downloads: [binary],
    answers: [pendingAnswer],
    connection,
  },
} satisfies Readonly<Record<string, AssignmentWorkspaceResponse>>;

export const challengeTickets = {
  revealed: {
    ticket: "ain1_0000000000000000000000000000000000000000000",
    generation: 1,
    createdAt: requestedAt,
    rotatedAt: null,
  },
  rotated: {
    ticket: "ain1_1111111111111111111111111111111111111111111",
    generation: 2,
    createdAt: requestedAt,
    rotatedAt: "2026-09-24T16:40:00+00:00",
  },
} satisfies Readonly<Record<string, ChallengeTicket>>;

export const answerVerdicts = {
  correct: { subpartKey: "answer", generationId, verdict: "correct" },
  incorrect: { subpartKey: "answer", generationId, verdict: "incorrect" },
  invalidFormat: {
    subpartKey: "answer",
    generationId,
    verdict: "invalid_format",
  },
  verifierError: {
    subpartKey: "answer",
    generationId,
    verdict: "verifier_error",
  },
  submittedForReview: {
    subpartKey: "answer",
    generationId,
    verdict: "submitted_for_review",
  },
} satisfies Readonly<Record<string, AssignmentWorkspaceAnswerResponse>>;

export interface WorkspaceFetcherRoutes {
  /** Body returned for the workspace status read. */
  readonly status?: AssignmentWorkspaceResponse;
  /** Bodies returned per mutation action, e.g. `start`, `submit_answer`, `reveal`. */
  readonly mutations?: Readonly<Record<string, unknown>>;
  /** Status code for every request, to exercise throttled and unavailable paths. */
  readonly statusCode?: number;
}

/**
 * Answer workspace requests from fixtures so tests can drive the real client,
 * parsing and mutation outcomes instead of stubbing them. Unrouted requests fail
 * closed, mirroring an unavailable API rather than inventing success.
 */
export function workspaceFetcher(routes: WorkspaceFetcherRoutes): Fetcher {
  return async (_input, init) => {
    const json = (body: unknown, status: number) =>
      new Response(JSON.stringify(body), {
        headers: { "Content-Type": "application/json" },
        status,
      });
    const failure = routes.statusCode ?? 404;
    if ((init?.method ?? "GET") === "GET") {
      return routes.status ? json(routes.status, routes.statusCode ?? 200) : json({}, failure);
    }
    // The client sends a JSON string; anything else is an unrouted request.
    const requestBody = typeof init?.body === "string" ? init.body : undefined;
    if (requestBody === undefined) return json({}, failure);
    const action = JSON.parse(requestBody).action as string | undefined;
    const mutation = action ? routes.mutations?.[action] : undefined;
    return mutation === undefined ? json({}, failure) : json(mutation, routes.statusCode ?? 200);
  };
}
