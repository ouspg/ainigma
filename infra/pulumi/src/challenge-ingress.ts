export interface ChallengeIngressGates {
  publicEnabled: boolean;
  workerEnabled: boolean;
}

/**
 * Resolve the two network gates while preserving the original single-switch
 * behavior for stacks that have not configured the private worker gate yet.
 */
export function resolveChallengeIngressGates(
  publicEnabled = false,
  workerEnabled: boolean | undefined,
): ChallengeIngressGates {
  const resolvedWorkerEnabled = workerEnabled ?? publicEnabled;
  if (publicEnabled && !resolvedWorkerEnabled) {
    throw new Error(
      "challengeIngressEnabled requires challengeWorkerIngressEnabled",
    );
  }

  return { publicEnabled, workerEnabled: resolvedWorkerEnabled };
}
