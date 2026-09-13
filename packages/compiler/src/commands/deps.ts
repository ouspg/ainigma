import { object } from "@optique/core/constructs";
import { message } from "@optique/core/message";
import { map, multiple, optional } from "@optique/core/modifiers";
import { option } from "@optique/core/primitives";
import { zod } from "@optique/zod";

import {
  packageManagerSchema,
  packageNamesSchema,
  packageNameSchema,
  projectPathSchema,
  logLevelSchema,
  type DependencyCheckCommand,
  type DependencyUpdateCommand,
} from "../domain/dependency-update.ts";

const projectSelectionParser = multiple(
  map(
    option("--project", zod(projectPathSchema, { metavar: "PATH", placeholder: "apps/web" }), {
      description: message`Limit the operation to a configured project path.`,
    }),
    (path) => projectPathSchema.parse(path),
  ),
);

const managerSelectionParser = multiple(
  option(
    "--manager",
    zod(packageManagerSchema, {
      metavar: "MANAGER",
      placeholder: packageManagerSchema.parse("npm"),
    }),
    { description: message`Limit the operation to a package manager.` },
  ),
);

const selectionParser = object({
  projects: projectSelectionParser,
  managers: managerSelectionParser,
});

const outputParser = map(
  option("--json", { description: message`Write the report as JSON.` }),
  (json): DependencyCheckCommand["output"] => (json ? "json" : "human"),
);

const logLevelParser = optional(
  option(
    "--log-level",
    zod(logLevelSchema, { metavar: "LEVEL", placeholder: logLevelSchema.parse("debug") }),
    {
      description: message`Write structured debug events to standard error.`,
    },
  ),
);

export const dependencyCheckCommandParser = map(
  object({
    selection: selectionParser,
    probeMajor: option("--probe-major", {
      description: message`Dry-run major candidates against their owning projects.`,
    }),
    output: outputParser,
    logLevel: logLevelParser,
  }),
  ({ selection, probeMajor, output, logLevel }): DependencyCheckCommand => ({
    kind: "deps.check",
    selection,
    probeMajor,
    output,
    logLevel,
  }),
);

const majorPackageParser = multiple(
  option(
    "--package",
    zod(packageNameSchema, { metavar: "NAME", placeholder: packageNameSchema.parse("astro") }),
    {
      description: message`Limit updates to this package; with --major, approve its major update without a prompt.`,
    },
  ),
);

export const dependencyUpdateCommandParser = map(
  object({
    managers: managerSelectionParser,
    major: option("--major", {
      description: message`Ask before applying each available major update.`,
    }),
    packageNames: majorPackageParser,
    output: outputParser,
    logLevel: logLevelParser,
  }),
  ({ managers, major, packageNames, output, logLevel }): DependencyUpdateCommand => ({
    kind: "deps.update",
    managers,
    mode:
      major && packageNames.length > 0
        ? { kind: "major.packages", packageNames: packageNamesSchema.parse(packageNames) }
        : major
          ? { kind: "major.interactive" }
          : packageNames.length > 0
            ? { kind: "compatible.packages", packageNames: packageNamesSchema.parse(packageNames) }
            : { kind: "compatible.all" },
    output,
    logLevel,
  }),
);
