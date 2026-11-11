import { describe, expect, it } from "vite-plus/test";
import type { AssignmentWorkspaceResponse, ChallengeTicket } from "./contract";
import {
  initialWorkspaceState,
  workspaceReducer,
  type WorkspaceEvent,
  type WorkspaceState,
} from "./workspace-state";

const instanceId = "70000000-0000-4000-8000-000000000003";
const ready = {
  workspace: {
    assignmentId: "70000000-0000-4000-8000-000000000001",
    assignmentKey: "shellcoding-lab3-task-3a",
    assignmentVersion: "1.0.0",
    hasInstance: true,
    state: "ready",
    generationId: "70000000-0000-4000-8000-000000000002",
    instanceId,
    requestedAt: "2026-09-19T09:55:00Z",
    failureCode: null,
    supportReference: null,
  },
  progress: { status: "in-progress", effectiveDeadline: null, generationLocked: false },
  downloads: [],
  answers: [{ subpartKey: "answer", completed: false }],
  connection: null,
} satisfies AssignmentWorkspaceResponse;
const ticket: ChallengeTicket = {
  ticket: `ain1_${"A".repeat(43)}`,
  generation: 4,
  createdAt: "2026-09-19T10:00:00Z",
  rotatedAt: null,
};

function reduce(events: readonly WorkspaceEvent[], from = initialWorkspaceState): WorkspaceState {
  return events.reduce(workspaceReducer, from);
}

describe("assignment workspace state", () => {
  it("keeps the last confirmed workspace visible when a later load fails", () => {
    const state = reduce([
      { type: "loaded", response: ready },
      { type: "requestFinished" },
      { type: "unavailable" },
    ]);
    expect(state).toMatchObject({
      response: ready,
      isUnavailable: true,
      request: { kind: "idle" },
    });
    expect(reduce([{ type: "loaded", response: ready }], state).isUnavailable).toBe(false);
  });

  it("holds one user request at a time", () => {
    const state = reduce([
      { type: "requested", request: { kind: "starting" } },
      { type: "requested", request: { kind: "controlling", action: "stop" } },
    ]);
    expect(state.request).toEqual({ kind: "controlling", action: "stop" });
  });

  it("drops a stop confirmation when the instance changes or stops", () => {
    const confirming = reduce([
      { type: "loaded", response: ready },
      { type: "confirming", action: "stop", instanceId },
    ]);
    expect(confirming.confirmation).toEqual({ action: "stop", instanceId });

    const replaced = {
      ...ready,
      workspace: { ...ready.workspace, instanceId: "70000000-0000-4000-8000-000000000004" },
    };
    expect(reduce([{ type: "loaded", response: replaced }], confirming).confirmation).toBeNull();

    const stopping = { ...ready, workspace: { ...ready.workspace, state: "stopping" as const } };
    expect(reduce([{ type: "loaded", response: stopping }], confirming).confirmation).toBeNull();
  });

  it("hides the account ticket once the lab is no longer ready", () => {
    const shown = reduce([
      { type: "loaded", response: ready },
      { type: "ticketRequested" },
      { type: "ticketShown", ticket },
    ]);
    expect(shown.ticket).toEqual({ kind: "shown", ticket, rotation: "idle" });

    const stopped = { ...ready, workspace: { ...ready.workspace, state: "stopped" as const } };
    expect(reduce([{ type: "loaded", response: stopped }], shown).ticket).toEqual({
      kind: "hidden",
    });
  });

  it("ignores a ticket that arrives after the reveal was cancelled", () => {
    const state = reduce([
      { type: "loaded", response: ready },
      { type: "ticketRequested" },
      { type: "ticketHidden" },
      { type: "ticketShown", ticket },
    ]);
    expect(state.ticket).toEqual({ kind: "hidden" });
  });

  it("replaces the ticket only after a confirmed rotation", () => {
    const rotated = { ...ticket, generation: 5 };
    const confirming = reduce([
      { type: "loaded", response: ready },
      { type: "ticketRequested" },
      { type: "ticketShown", ticket },
      { type: "rotation", rotation: "confirming" },
    ]);
    expect(reduce([{ type: "ticketShown", ticket: rotated }], confirming).ticket).toMatchObject({
      ticket: { generation: 4 },
      rotation: "confirming",
    });
    expect(
      reduce(
        [
          { type: "rotation", rotation: "rotating" },
          { type: "ticketShown", ticket: rotated },
        ],
        confirming,
      ).ticket,
    ).toEqual({ kind: "shown", ticket: rotated, rotation: "idle" });
  });
});
