import { object } from "@optique/core/constructs";
import { message } from "@optique/core/message";
import { map, multiple, optional } from "@optique/core/modifiers";
import { option } from "@optique/core/primitives";
import { zod } from "@optique/zod";
import { z } from "zod";

import {
  dependencyCheckCommand,
  dependencyUpdateCommand,
  packageManagerSchema,
  projectPathSchema,
  logLevelSchema,
  type DependencyOutput,
  type LogLevel,
  type PackageManager,
} from "../domain/dependency-update.ts";

function dependencyOutput(json: boolean): DependencyOutput {
  return json ? "json" : "human";
}

const projectSelectionParser = multiple(
  map(
    option(
      "--project",
      zod<string>(projectPathSchema, { metavar: "PATH", placeholder: "apps/web" }),
      { description: message`Limit the operation to a configured project path.` },
    ),
    (value) => projectPathSchema.parse(value),
  ),
);

const managerSelectionParser = multiple(
  option(
    "--manager",
    zod<PackageManager>(packageManagerSchema, { metavar: "MANAGER", placeholder: "npm" }),
    { description: message`Limit the operation to a package manager.` },
  ),
);

function selectionParser() {
  return object({
    projects: projectSelectionParser,
    managers: managerSelectionParser,
  });
}

function updateSelectionParser() {
  return map(object({ managers: managerSelectionParser }), ({ managers }) => ({
    projects: [],
    managers,
  }));
}

const outputParser = map(
  option("--json", { description: message`Write the report as JSON.` }),
  dependencyOutput,
);

const logLevelParser = optional(
  option("--log-level", zod<LogLevel>(logLevelSchema, { metavar: "LEVEL", placeholder: "debug" }), {
    description: message`Write structured debug events to standard error.`,
  }),
);

export const dependencyCheckCommandParser = map(
  object({
    selection: selectionParser(),
    probeMajor: option("--probe-major", {
      description: message`Dry-run major candidates against their owning projects.`,
    }),
    output: outputParser,
    logLevel: logLevelParser,
  }),
  ({ selection, probeMajor, output, logLevel }) =>
    dependencyCheckCommand(selection, probeMajor, output, logLevel),
);

const majorPackageParser = multiple(
  option("--package", zod<string>(z.string().min(1), { metavar: "NAME", placeholder: "astro" }), {
    description: message`Limit updates to this package; with --major, approve its major update without a prompt.`,
  }),
);

export const dependencyUpdateCommandParser = map(
  object({
    selection: updateSelectionParser(),
    major: option("--major", {
      description: message`Ask before applying each available major update.`,
    }),
    packageNames: majorPackageParser,
    output: outputParser,
    logLevel: logLevelParser,
  }),
  ({ selection, major, packageNames, output, logLevel }) =>
    dependencyUpdateCommand(
      selection,
      major && packageNames.length > 0
        ? { kind: "packages", packageNames }
        : major
          ? { kind: "interactive" }
          : { kind: "none" },
      packageNames,
      output,
      logLevel,
    ),
);
