import { or } from "@optique/core/constructs";
import { message } from "@optique/core/message";
import { command, constant } from "@optique/core/primitives";
import { defineProgram } from "@optique/core/program";

import packageMetadata from "../package.json" with { type: "json" };
import { checkCommandParser } from "./commands/check.ts";
import { dependencyCheckCommandParser, dependencyUpdateCommandParser } from "./commands/deps.ts";
import { offeringCreateCommandParser } from "./commands/offering.ts";
import { staticCommands } from "./domain/command.ts";

const courseParser = command(
  "course",
  or(
    command("check", checkCommandParser, { brief: message`Validate a course definition.` }),
    command("build", constant(staticCommands.courseBuild), {
      brief: message`Build a course release.`,
    }),
    command("diff", constant(staticCommands.courseDiff), {
      brief: message`Compare course releases.`,
    }),
    command("test", constant(staticCommands.courseTest), {
      brief: message`Test a course release.`,
    }),
    command("publish", constant(staticCommands.coursePublish), {
      brief: message`Publish a course release.`,
    }),
  ),
  { brief: message`Validate, build, diff, test, and publish course releases.` },
);

const offeringParser = command(
  "offering",
  command("create", offeringCreateCommandParser, {
    brief: message`Create an offering and its initial owner.`,
  }),
  { brief: message`Create operational course offerings.` },
);

const parser = or(
  courseParser,
  offeringParser,
  command(
    "deps",
    or(
      command("check", dependencyCheckCommandParser, {
        brief: message`Inspect repository dependency updates without changing files.`,
      }),
      command("update", dependencyUpdateCommandParser, {
        brief: message`Apply compatible updates and optionally approve major updates.`,
      }),
    ),
    { brief: message`Inspect and update repository dependency versions.` },
  ),
  command("inspect", constant(staticCommands.inspect), {
    brief: message`Inspect published releases, workers, and queues.`,
  }),
);

export const packageVersion = packageMetadata.version;
export const program = defineProgram({
  parser,
  metadata: {
    name: "ainigma",
    version: packageVersion,
    brief: message`Course compiler and developer/operator CLI.`,
  },
});
