import { describe, expect, it } from "vite-plus/test";

import { parseSync } from "@optique/core/parser";

import type { CargoDependencyAdapter, NpmDependencyAdapter } from "../domain/dependency-update.ts";
import { dependencyCheckCommandParser, dependencyUpdateCommandParser } from "./deps.ts";

function valueFor<T>(
  result: { readonly success: true; readonly value: T } | { readonly success: false },
): T {
  if (!result.success) {
    throw new Error("expected a command");
  }
  return result.value;
}

describe("dependency command parser", () => {
  it("builds a human check command by default", () => {
    expect(valueFor(parseSync(dependencyCheckCommandParser, []))).toEqual({
      kind: "deps.check",
      selection: { projects: [], managers: [] },
      probeMajor: false,
      output: "human",
    });
  });

  it("keeps repeatable project and manager selection explicit", () => {
    expect(
      valueFor(
        parseSync(dependencyCheckCommandParser, [
          "--project",
          "apps/web",
          "--project",
          "docs",
          "--manager",
          "npm",
          "--probe-major",
          "--json",
        ]),
      ),
    ).toEqual({
      kind: "deps.check",
      selection: { projects: ["apps/web", "docs"], managers: ["npm"] },
      probeMajor: true,
      output: "json",
    });
  });

  it("models compatible updates and major-update consent separately", () => {
    expect(valueFor(parseSync(dependencyUpdateCommandParser, ["--json"]))).toEqual({
      kind: "deps.update",
      selection: { projects: [], managers: [] },
      majorUpdateApproval: { kind: "none" },
      packageNames: [],
      output: "json",
    });
    expect(valueFor(parseSync(dependencyUpdateCommandParser, ["--major"]))).toEqual({
      kind: "deps.update",
      selection: { projects: [], managers: [] },
      majorUpdateApproval: { kind: "interactive" },
      packageNames: [],
      output: "human",
    });
    expect(valueFor(parseSync(dependencyUpdateCommandParser, ["--package", "astro"]))).toEqual({
      kind: "deps.update",
      selection: { projects: [], managers: [] },
      majorUpdateApproval: { kind: "none" },
      packageNames: ["astro"],
      output: "human",
    });
    expect(
      valueFor(parseSync(dependencyUpdateCommandParser, ["--major", "--package", "astro"])),
    ).toEqual({
      kind: "deps.update",
      selection: { projects: [], managers: [] },
      majorUpdateApproval: { kind: "packages", packageNames: ["astro"] },
      packageNames: ["astro"],
      output: "human",
    });
  });

  it("rejects an escaping project path", () => {
    expect(parseSync(dependencyCheckCommandParser, ["--project", "../outside"]).success).toBe(
      false,
    );
  });
});

function compileTimeAdapterContracts(
  npm: NpmDependencyAdapter,
  cargo: CargoDependencyAdapter,
): void {
  void npm.apply;
  void cargo.apply;
}

void compileTimeAdapterContracts;
