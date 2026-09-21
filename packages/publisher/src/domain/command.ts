import type { CheckCommand } from "./check-command.ts";
import type { DependencyCommand } from "./dependency-update.ts";
import type { OfferingCreateCommand } from "./offering-create.ts";

export const staticCommands = {
  courseBuild: { kind: "course.build" },
  courseDiff: { kind: "course.diff" },
  courseTest: { kind: "course.test" },
  coursePublish: { kind: "course.publish" },
  inspect: { kind: "inspect" },
} as const;

type StaticCommand = (typeof staticCommands)[keyof typeof staticCommands];

export type AinigmaCommand =
  | CheckCommand
  | DependencyCommand
  | OfferingCreateCommand
  | StaticCommand;
