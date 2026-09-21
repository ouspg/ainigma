import type { Program } from "@optique/core/program";
import { runSync, type RunOptions } from "@optique/run";

export type CliIo = Readonly<{
  readonly out: (text: string) => void;
  readonly err: (text: string) => void;
}>;

export const exitCode = {
  success: 0,
  failure: 1,
  usage: 2,
} as const;

export class CliExit extends Error {
  public readonly code: number;

  public constructor(code: number) {
    super(`CLI exited with code ${code}.`);
    this.code = code;
  }
}

export const defaultCliIo: CliIo = {
  out: (text) => process.stdout.write(text),
  err: (text) => process.stderr.write(text),
};

export const renderLine = (write: (text: string) => void, text: string): void => write(`${text}\n`);

export type CliProgramOptions = Omit<RunOptions, "args" | "stdout" | "stderr" | "onExit">;

export function runCliProgram<T>(
  program: Program<"sync", T>,
  argv: readonly string[],
  io: CliIo = defaultCliIo,
  options: CliProgramOptions = {},
): T {
  const runOptions: RunOptions = {
    ...options,
    args: argv,
    stdout: (text) => renderLine(io.out, text),
    stderr: (text) => renderLine(io.err, text),
    onExit: (code): never => {
      throw new CliExit(code);
    },
  };
  return runSync<T, RunOptions>(program, runOptions);
}
