import type { InstanceAction } from "./client";
import type { AssignmentWorkspaceResponse, ChallengeTicket } from "./contract";

/** The one user-initiated request in flight. Background refreshes and polls are not requests. */
export type WorkspaceRequest =
  | { readonly kind: "idle" }
  | { readonly kind: "refreshing" }
  | { readonly kind: "starting" }
  | { readonly kind: "controlling"; readonly action: InstanceAction };

/** The account ticket is secret material, so it is shown only while a ready lab exists. */
export type TicketState =
  | { readonly kind: "hidden" }
  | { readonly kind: "revealing" }
  | {
      readonly kind: "shown";
      readonly ticket: ChallengeTicket;
      readonly rotation: "idle" | "confirming" | "rotating";
    };

export interface WorkspaceState {
  /** The last workspace the server confirmed. It stays visible while a later load fails. */
  readonly response: AssignmentWorkspaceResponse | null;
  readonly isUnavailable: boolean;
  readonly request: WorkspaceRequest;
  /** A stop or restart waiting for a second click, bound to the instance it was offered for. */
  readonly confirmation: { readonly action: InstanceAction; readonly instanceId: string } | null;
  readonly ticket: TicketState;
}

export type WorkspaceEvent =
  | { readonly type: "requested"; readonly request: Exclude<WorkspaceRequest, { kind: "idle" }> }
  | { readonly type: "requestFinished" }
  | { readonly type: "loaded"; readonly response: AssignmentWorkspaceResponse }
  | { readonly type: "unavailable" }
  | { readonly type: "confirming"; readonly action: InstanceAction; readonly instanceId: string }
  | { readonly type: "confirmationCancelled" }
  | { readonly type: "ticketRequested" }
  | { readonly type: "ticketShown"; readonly ticket: ChallengeTicket }
  | { readonly type: "ticketHidden" }
  | { readonly type: "rotation"; readonly rotation: "idle" | "confirming" | "rotating" };

export const initialWorkspaceState: WorkspaceState = {
  response: null,
  isUnavailable: false,
  request: { kind: "refreshing" },
  confirmation: null,
  ticket: { kind: "hidden" },
};

function hasReadyInstance(response: AssignmentWorkspaceResponse): boolean {
  return response.workspace.state === "ready" && response.workspace.hasInstance;
}

export function workspaceReducer(state: WorkspaceState, event: WorkspaceEvent): WorkspaceState {
  switch (event.type) {
    case "requested":
      return { ...state, request: event.request };
    case "requestFinished":
      return { ...state, request: { kind: "idle" } };
    case "loaded": {
      const { workspace } = event.response;
      const confirmation =
        state.confirmation?.instanceId === workspace.instanceId &&
        (workspace.state === "ready" || workspace.state === "provisioning")
          ? state.confirmation
          : null;
      return {
        ...state,
        response: event.response,
        isUnavailable: false,
        confirmation,
        ticket: hasReadyInstance(event.response) ? state.ticket : { kind: "hidden" },
      };
    }
    case "unavailable":
      return { ...state, isUnavailable: true };
    case "confirming":
      return { ...state, confirmation: { action: event.action, instanceId: event.instanceId } };
    case "confirmationCancelled":
      return { ...state, confirmation: null };
    case "ticketRequested":
      return { ...state, ticket: { kind: "revealing" } };
    case "ticketShown":
      // A reveal or rotation that resolves after the lab stopped stays hidden.
      return state.ticket.kind === "revealing" ||
        (state.ticket.kind === "shown" && state.ticket.rotation === "rotating")
        ? { ...state, ticket: { kind: "shown", ticket: event.ticket, rotation: "idle" } }
        : state;
    case "ticketHidden":
      return { ...state, ticket: { kind: "hidden" } };
    case "rotation":
      return state.ticket.kind === "shown"
        ? { ...state, ticket: { ...state.ticket, rotation: event.rotation } }
        : state;
  }
}
