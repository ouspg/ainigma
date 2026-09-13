import type {
  DependencyCandidateProbe,
  DependencyCandidateProbeRequest,
  PackageManager,
  ProcessExecutor,
  ProcessInvocation,
} from "../domain/dependency-update.ts";

export async function runResolutionProbe<M extends PackageManager>(
  request: DependencyCandidateProbeRequest<M>,
  invocation: ProcessInvocation,
  executor: ProcessExecutor,
): Promise<DependencyCandidateProbe<M>> {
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
