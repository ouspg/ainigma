import { or } from "@optique/core/constructs";
import { message } from "@optique/core/message";
import { command, constant } from "@optique/core/primitives";
import { defineProgram } from "@optique/core/program";

import packageMetadata from "../package.json" with { type: "json" };
import { checkCommandParser } from "./commands/check.ts";
import { bootstrapTaskCommandParser } from "./commands/bootstrap-task.ts";
import { publishTasksCommandParser } from "./commands/publish-tasks.ts";
import { dependencyCheckCommandParser, dependencyUpdateCommandParser } from "./commands/deps.ts";
import { offeringCreateCommandParser } from "./commands/offering.ts";
import { staticCommands } from "./domain/command.ts";

const trackParser = command(
  "track",
  or(
    command("check", checkCommandParser, { brief: message`Validate a track.` }),
    command("build", constant(staticCommands.trackBuild), {
      brief: message`Build a track release.`,
    }),
    command("diff", constant(staticCommands.trackDiff), {
      brief: message`Compare track releases.`,
    }),
    command("test", constant(staticCommands.trackTest), {
      brief: message`Test a track release.`,
    }),
    command("publish-bootstrap-task", bootstrapTaskCommandParser, {
      brief: message`Publish one temporary remote-instance task for hard-coded remote workers.`,
    }),
    command("publish-tasks", publishTasksCommandParser, {
      brief: message`Publish a validated TOML task release to one offering.`,
    }),
  ),
  { brief: message`Validate, build, diff, and test track releases.` },
);

const offeringParser = command(
  "offering",
  or(
    command("create", offeringCreateCommandParser, {
      brief: message`Create an offering and its initial owner.`,
    }),
    command("archive", constant(staticCommands.offeringArchive), {
      brief: message`Archive the current offering as an immutable historical snapshot.`,
    }),
  ),
  { brief: message`Create and archive operational track offerings.` },
);

const parser = or(
  trackParser,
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
    brief: message`Track compiler and developer/operator CLI.`,
  },
});
