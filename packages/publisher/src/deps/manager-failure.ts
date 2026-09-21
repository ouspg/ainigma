import type {
  ManagerFailure,
  ManagerOutput,
  PackageManager,
  ProcessInvocation,
  ProcessResult,
} from "../domain/dependency-update.ts";

type CompletedProcess = Extract<ProcessResult, { readonly kind: "process.completed" }>;
type ProcessOutput = Pick<CompletedProcess, "stdout" | "stderr">;

export const managerUnavailable = <M extends PackageManager>(
  manager: M,
  executable: string,
  message: string,
): ManagerFailure<M> => ({ kind: "manager.unavailable", manager, executable, message });

export const managerFailed = <M extends PackageManager>(
  manager: M,
  executable: string,
  message: string,
  { exitCode, stdout, stderr }: CompletedProcess,
): ManagerFailure<M> => ({
  kind: "manager.failed",
  manager,
  executable,
  exitCode,
  stdout,
  stderr,
  message,
});

export const invalidManagerOutput = <M extends PackageManager>(
  manager: M,
  executable: string,
  message: string,
  { stdout, stderr }: ProcessOutput = { stdout: "", stderr: "" },
): ManagerFailure<M> => ({
  kind: "manager.output.invalid",
  manager,
  executable,
  message,
  stdout,
  stderr,
});

export const managerOutput = <M extends PackageManager>(
  manager: M,
  operation: ManagerOutput<M>["operation"],
  { executable, arguments: arguments_, cwd }: ProcessInvocation,
  { stdout, stderr }: CompletedProcess,
): ManagerOutput<M> => ({
  manager,
  operation,
  executable,
  arguments: arguments_,
  cwd,
  stdout,
  stderr,
});
