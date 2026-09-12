import { describe, expect, it } from "vite-plus/test";

import { terminalStyle } from "./terminal-style.ts";

describe("terminalStyle", () => {
  it("uses colors in an interactive terminal", () => {
    expect(
      terminalStyle({ isTerminal: true, noColor: undefined, forceColor: undefined }).success(
        "complete",
      ),
    ).toBe("\u001B[32mcomplete\u001B[0m");
  });

  it("respects NO_COLOR and FORCE_COLOR", () => {
    expect(
      terminalStyle({ isTerminal: true, noColor: "1", forceColor: "1" }).warning("warning"),
    ).toBe("warning");
    expect(
      terminalStyle({ isTerminal: false, noColor: undefined, forceColor: "1" }).failure("failure"),
    ).toBe("\u001B[31mfailure\u001B[0m");
  });
});
