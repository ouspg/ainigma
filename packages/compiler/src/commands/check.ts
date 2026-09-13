import { conditional, object, or } from "@optique/core/constructs";
import { message } from "@optique/core/message";
import { map, optional } from "@optique/core/modifiers";
import { flag, option } from "@optique/core/primitives";
import { zod } from "@optique/zod";

import {
  colorModeSchema,
  type CheckCommand,
  type Input,
  type Output,
} from "../domain/check-command.ts";
import { filePathSchema } from "../domain/file-path.ts";

const fileInputParser = map(
  option(
    "--file",
    zod(filePathSchema, {
      metavar: "PATH",
      placeholder: "course.md",
    }),
    { description: message`Read the course definition from PATH.` },
  ),
  (path): Input => ({ kind: "file", path: filePathSchema.parse(path) }),
);

const stdinInputParser = map(
  flag("--stdin", {
    description: message`Read the course definition from standard input.`,
  }),
  (): Input => ({ kind: "stdin" }),
);

const inputParser = or(fileInputParser, stdinInputParser);

const outputParser = map(
  conditional(
    map(flag("--json", { description: message`Write diagnostics as JSON.` }), (): "json" => "json"),
    {
      json: map(
        option("--pretty", { description: message`Indent JSON output.` }),
        (pretty): Output => ({ kind: "json", pretty }),
      ),
    },
    map(
      optional(
        option(
          "--color",
          zod(colorModeSchema, {
            metavar: "MODE",
            placeholder: colorModeSchema.parse("auto"),
          }),
          { description: message`Set human-output color mode.` },
        ),
      ),
      (color): Output => ({ kind: "human", color: color ?? "auto" }),
    ),
  ),
  ([, output]) => output,
);

export const checkCommandParser = map(
  object({ input: inputParser, output: outputParser }),
  ({ input, output }): CheckCommand => ({ kind: "check", input, output }),
);
