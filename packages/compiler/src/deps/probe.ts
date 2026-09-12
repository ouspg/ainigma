import type {
  DependencyCandidateProbe,
  DependencyCandidateProbeRequest,
  ProcessExecutor,
  ProcessInvocation,
} from "../domain/dependency-update.ts";

export async function runResolutionProbe(
  request: DependencyCandidateProbeRequest,
  invocation: ProcessInvocation,
  executor: ProcessExecutor,
): Promise<DependencyCandidateProbe> {
  const result = await executor.run(invocation);
  if (result.kind === "process.unavailable") {
    return {
      kind: "candidate.failed",
      request,
      error: {
        kind: "manager.unavailable",
        manager: request.resolutionRoot.manager,
        executable: invocation.executable,
        message: result.message,
      },
    };
  }
  if (result.exitCode !== 0) {
    return {
      kind: "candidate.rejected",
      request,
      exitCode: result.exitCode,
      stdout: result.stdout,
      stderr: result.stderr,
      diagnostic: { kind: "none" },
    };
  }
  return { kind: "candidate.resolvable", request, verification: "resolution-only" };
}
