import type { CheckCommand } from "./check-command.ts";
import type { BootstrapAssignmentCommand } from "./bootstrap-assignment.ts";
import type { DependencyCommand } from "./dependency-update.ts";
import type { OfferingCreateCommand } from "./offering-create.ts";

export const staticCommands = {
  courseBuild: { kind: "course.build" },
  courseDiff: { kind: "course.diff" },
  courseTest: { kind: "course.test" },
  offeringArchive: { kind: "offering.archive" },
  inspect: { kind: "inspect" },
} as const;

type StaticCommand = (typeof staticCommands)[keyof typeof staticCommands];

export type AinigmaCommand =
  | BootstrapAssignmentCommand
  | CheckCommand
  | DependencyCommand
  | OfferingCreateCommand
  | StaticCommand;
