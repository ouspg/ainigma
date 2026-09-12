import { conditional, object, or } from "@optique/core/constructs";
import { message } from "@optique/core/message";
import { map, optional } from "@optique/core/modifiers";
import { flag, option } from "@optique/core/primitives";
import { parseSync, type Result as OptiqueResult } from "@optique/core/parser";
import { zod } from "@optique/zod";

import {
  checkCommand,
  colorModeSchema,
  fileInput,
  humanOutput,
  jsonOutput,
  stdinInput,
  type CheckCommand,
  type ColorMode,
  type Input,
  type Output,
} from "../domain/check-command.ts";
import { filePathSchema } from "../domain/file-path.ts";

function fileInputFromCli(value: string): Input {
  return fileInput(filePathSchema.parse(value));
}

function jsonDiscriminator(): "json" {
  return "json";
}

const fileInputParser = map(
  option(
    "--file",
    zod<string>(filePathSchema, {
      metavar: "PATH",
      placeholder: "course.md",
    }),
    { description: message`Read the course definition from PATH.` },
  ),
  fileInputFromCli,
);

const stdinInputParser = map(
  flag("--stdin", {
    description: message`Read the course definition from standard input.`,
  }),
  stdinInput,
);

const inputParser = or(fileInputParser, stdinInputParser);

const outputParser = map(
  conditional(
    map(flag("--json", { description: message`Write diagnostics as JSON.` }), jsonDiscriminator),
    {
      json: map(option("--pretty", { description: message`Indent JSON output.` }), jsonOutput),
    },
    map(
      optional(
        option(
          "--color",
          zod<ColorMode>(colorModeSchema, {
            metavar: "MODE",
            placeholder: "auto",
          }),
          { description: message`Set human-output color mode.` },
        ),
      ),
      (color) => humanOutput(color ?? "auto"),
    ),
  ),
  ([, output]) => output,
);

export const checkCommandParser = map(
  object({ input: inputParser, output: outputParser }),
  ({ input, output }) => checkCommand(input, output),
);

export function parseCheck(argv: readonly string[]): OptiqueResult<CheckCommand> {
  return parseSync(checkCommandParser, argv);
}

export type { CheckCommand, Input, Output };
