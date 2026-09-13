import type { LogLevel } from "../domain/dependency-update.ts";

export type DebugLogger = {
  readonly debug: (object: object, message: string) => void;
  readonly error: (object: object, message: string) => void;
};

export const silentLogger: DebugLogger = {
  debug() {},
  error() {},
};

export function commandLogger(level: LogLevel | undefined): DebugLogger {
  if (level !== "debug") return silentLogger;
  const write = (severity: "debug" | "error", object: object, message: string): void => {
    process.stderr.write(
      `${JSON.stringify({ level: severity, time: Date.now(), ...object, msg: message })}\n`,
    );
  };
  return {
    debug: (object, message) => write("debug", object, message),
    error: (object, message) => write("error", object, message),
  };
}
