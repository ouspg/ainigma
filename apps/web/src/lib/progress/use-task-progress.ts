import { useCallback, useEffect, useRef, useState } from "react";
import type { CourseOfferingKey } from "../learning/identifiers";
import { loadChallengeProgress } from "../challenges/client";
import type { TaskProgress } from "./assignment-progress";

export interface TaskProgressState {
  progress: TaskProgress | null;
  isLoading: boolean;
  hasError: boolean;
  refresh: () => Promise<void>;
  updateProgress: (progress: TaskProgress) => void;
}

/**
 * Loads server-verified progress for one task and keeps successful submissions
 * in React state until the next server refresh. It deliberately has no
 * browser persistence: Supabase is the source of truth.
 */
export function useTaskProgress(offeringKey: CourseOfferingKey, taskId: string): TaskProgressState {
  const [progress, setProgress] = useState<TaskProgress | null>(null);
  const [isLoading, setIsLoading] = useState(true);
  const [hasError, setHasError] = useState(false);
  const requestIdRef = useRef(0);

  const refresh = useCallback(async () => {
    const requestId = requestIdRef.current + 1;
    requestIdRef.current = requestId;
    setIsLoading(true);
    setHasError(false);

    const nextProgress = await loadChallengeProgress(offeringKey, taskId);
    if (requestIdRef.current !== requestId) return;

    setProgress(nextProgress);
    setHasError(nextProgress === null);
    setIsLoading(false);
  }, [offeringKey, taskId]);

  useEffect(() => {
    setProgress(null);
    void refresh();
  }, [refresh]);

  const updateProgress = useCallback(
    (nextProgress: TaskProgress) => {
      if (nextProgress.assignmentKey !== taskId) return;
      setProgress(nextProgress);
      setHasError(false);
    },
    [taskId],
  );

  return { progress, isLoading, hasError, refresh, updateProgress };
}
