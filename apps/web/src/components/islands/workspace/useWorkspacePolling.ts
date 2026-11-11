import { useEffect, useRef, useState } from "react";
import type { AssignmentWorkspaceStatus } from "../../../lib/assignment-workspace/contract";

const pollingStates = new Set<AssignmentWorkspaceStatus["state"]>([
  "building",
  "waiting_for_capacity",
  "provisioning",
  "stopping",
]);

/** Exponential backoff per transitional state: 2 s, 4 s, 8 s, then every 10 s. */
function workspacePollDelay(attempt: number): number {
  return Math.min(2_000 * 2 ** attempt, 10_000);
}

/**
 * Re-reads the workspace while it is in a transitional state. A result that arrives
 * after the state changed or the island unmounted is discarded, so a slow poll can
 * never overwrite a newer response.
 */
export function useWorkspacePolling<Result>(
  state: AssignmentWorkspaceStatus["state"] | null,
  load: () => Promise<Result>,
  apply: (result: Result) => void,
): void {
  const attempt = useRef(0);
  const polledState = useRef(state);
  const [revision, setRevision] = useState(0);

  useEffect(() => {
    if (polledState.current !== state) {
      attempt.current = 0;
      polledState.current = state;
    }
    if (!state || !pollingStates.has(state)) return;

    let active = true;
    const timeout = globalThis.setTimeout(() => {
      void load().then((result) => {
        if (!active) return;
        attempt.current += 1;
        apply(result);
        setRevision((value) => value + 1);
      });
    }, workspacePollDelay(attempt.current));
    return () => {
      active = false;
      globalThis.clearTimeout(timeout);
    };
  }, [apply, load, revision, state]);
}
