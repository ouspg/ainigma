import type { CheckCommand } from "./check-command.ts";
import type { BootstrapTaskCommand } from "./bootstrap-task.ts";
import type { DependencyCommand } from "./dependency-update.ts";
import type { OfferingCreateCommand } from "./offering-create.ts";
import type { PublishTasksCommand } from "./publish-tasks.ts";

export const staticCommands = {
  trackBuild: { kind: "track.build" },
  trackDiff: { kind: "track.diff" },
  trackTest: { kind: "track.test" },
  offeringArchive: { kind: "offering.archive" },
  inspect: { kind: "inspect" },
} as const;

type StaticCommand = (typeof staticCommands)[keyof typeof staticCommands];

export type AinigmaCommand =
  | BootstrapTaskCommand
  | CheckCommand
  | DependencyCommand
  | OfferingCreateCommand
  | PublishTasksCommand
  | StaticCommand;
