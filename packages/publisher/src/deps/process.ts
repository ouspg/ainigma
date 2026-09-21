import { spawn } from "node:child_process";
import { resolve } from "node:path";

import type { ProcessExecutor } from "../domain/dependency-update.ts";
import type { DebugLogger } from "../reporting/logger.ts";

export function processExecutor(repositoryRoot: string, logger: DebugLogger): ProcessExecutor {
  return {
    run(invocation) {
      return new Promise((complete) => {
        const startedAt = performance.now();
        let completed = false;
        const command = {
          executable: invocation.executable,
          arguments: invocation.arguments,
          cwd: invocation.cwd,
        };
        logger.debug({ command }, "Running package-manager command");
        const child = spawn(invocation.executable, invocation.arguments, {
          cwd: resolve(repositoryRoot, invocation.cwd),
          shell: false,
          env: { ...process.env, ...invocation.environment },
        });
        let stdout = "";
        let stderr = "";
        child.stdout.setEncoding("utf8");
        child.stderr.setEncoding("utf8");
        child.stdout.on("data", (chunk: string) => {
          stdout += chunk;
        });
        child.stderr.on("data", (chunk: string) => {
          stderr += chunk;
        });
        child.once("error", (error: Error) => {
          completed = true;
          logger.error(
            {
              command,
              durationMilliseconds: performance.now() - startedAt,
              error: error.message,
            },
            "Package-manager command was unavailable",
          );
          complete({ kind: "process.unavailable", message: error.message });
        });
        child.once("close", (exitCode) => {
          if (completed) return;
          completed = true;
          logger.debug(
            {
              command,
              durationMilliseconds: performance.now() - startedAt,
              exitCode: exitCode ?? 1,
            },
            "Package-manager command completed",
          );
          complete({ kind: "process.completed", exitCode: exitCode ?? 1, stdout, stderr });
        });
      });
    },
  };
}
