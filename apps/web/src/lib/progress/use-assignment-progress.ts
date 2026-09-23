import { useCallback, useEffect, useRef, useState } from "react";
import { loadChallengeProgress } from "../challenges/client";
import type { CourseRouteKey } from "../learning/identifiers";
import type { AssignmentProgress } from "./assignment-progress-contract";

export interface AssignmentProgressState {
  progress: AssignmentProgress | null;
  isLoading: boolean;
  hasError: boolean;
  refresh: () => Promise<void>;
  updateProgress: (progress: AssignmentProgress) => void;
}

/**
 * Loads server-verified progress for one assignment and keeps successful submissions
 * in React state until the next server refresh. It deliberately has no
 * browser persistence: Supabase is the source of truth.
 */
export function useAssignmentProgress(
  courseRouteKey: CourseRouteKey,
  assignmentKey: string,
): AssignmentProgressState {
  const [progress, setProgress] = useState<AssignmentProgress | null>(null);
  const [isLoading, setIsLoading] = useState(true);
  const [hasError, setHasError] = useState(false);
  const requestIdRef = useRef(0);

  const refresh = useCallback(async () => {
    const requestId = requestIdRef.current + 1;
    requestIdRef.current = requestId;
    setIsLoading(true);
    setHasError(false);

    const nextProgress = await loadChallengeProgress(courseRouteKey, assignmentKey);
    if (requestIdRef.current !== requestId) return;

    setProgress(nextProgress);
    setHasError(nextProgress === null);
    setIsLoading(false);
  }, [assignmentKey, courseRouteKey]);

  useEffect(() => {
    setProgress(null);
    void refresh();
  }, [refresh]);

  const updateProgress = useCallback(
    (nextProgress: AssignmentProgress) => {
      if (nextProgress.assignmentKey !== assignmentKey) return;
      setProgress(nextProgress);
      setHasError(false);
    },
    [assignmentKey],
  );

  return { progress, isLoading, hasError, refresh, updateProgress };
}
