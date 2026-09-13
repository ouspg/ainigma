import { describe, expect, it } from "vite-plus/test";
import { parseSync } from "@optique/core/parser";

import type { CheckCommand, Input, Output } from "../domain/check-command.ts";
import { checkCommandParser } from "./check.ts";

const parseCheck = (argv: readonly string[]) => parseSync(checkCommandParser, argv);

function commandFor(argv: readonly string[]): CheckCommand {
  const result = parseCheck(argv);
  if (!result.success) {
    throw new Error("expected a command");
  }
  return result.value;
}

describe("check command parser", () => {
  it("builds a file command with human output by default", () => {
    expect(commandFor(["--file", "courses/x.md"])).toEqual({
      kind: "check",
      input: { kind: "file", path: "courses/x.md" },
      output: { kind: "human", color: "auto" },
    });
  });

  it("builds a standard-input command with pretty JSON output", () => {
    expect(commandFor(["--stdin", "--json", "--pretty"])).toEqual({
      kind: "check",
      input: { kind: "stdin" },
      output: { kind: "json", pretty: true },
    });
  });

  it("accepts an explicit human color mode", () => {
    expect(commandFor(["--stdin", "--color=never"])).toEqual({
      kind: "check",
      input: { kind: "stdin" },
      output: { kind: "human", color: "never" },
    });
  });

  it("does not mutate its arguments", () => {
    const argv = Object.freeze(["--stdin", "--json"]);
    expect(commandFor(argv).output).toEqual({ kind: "json", pretty: false });
  });

  for (const argv of [
    [],
    ["--file", "a.md", "--stdin"],
    ["--stdin", "--pretty"],
    ["--stdin", "--json", "--color", "auto"],
    ["--file", ""],
    ["--file", "a.md", "--file", "b.md"],
    ["--stdin", "--color", "sometimes"],
    ["--unknown"],
    ["--file"],
    ["--stdin", "extra"],
  ] as const) {
    it(`rejects ${argv.join(" ") || "(no arguments)"}`, () => {
      expect(parseCheck(argv).success).toBe(false);
    });
  }
});

/** Compile-time domain contracts. */
function compileTimeContracts(): void {
  const argv: readonly string[] = [];

  function handle(command: CheckCommand): string {
    return command.input.kind;
  }

  // @ts-expect-error a handler accepts a decoded command, not raw argv
  handle(argv);

  // @ts-expect-error file input requires a validated FilePath
  const fileInput: Input = { kind: "file", path: "courses/x.md" };

  // @ts-expect-error human output cannot carry JSON pretty-printing
  const humanOutput: Output = { kind: "human", color: "auto", pretty: true };

  // @ts-expect-error JSON output cannot carry a color mode
  const jsonOutput: Output = { kind: "json", pretty: false, color: "auto" };

  void fileInput;
  void humanOutput;
  void jsonOutput;
}

void compileTimeContracts;
