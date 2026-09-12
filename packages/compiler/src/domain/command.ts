import type { CheckCommand } from "./check-command.ts";
import type { DependencyCommand } from "./dependency-update.ts";

export type CourseBuildCommand = { readonly kind: "course.build" };
export type CourseDiffCommand = { readonly kind: "course.diff" };
export type CourseTestCommand = { readonly kind: "course.test" };
export type CoursePublishCommand = { readonly kind: "course.publish" };
export type InspectCommand = { readonly kind: "inspect" };

export type AinigmaCommand =
  | CheckCommand
  | CourseBuildCommand
  | CourseDiffCommand
  | CourseTestCommand
  | CoursePublishCommand
  | DependencyCommand
  | InspectCommand;

export function courseBuildCommand(): CourseBuildCommand {
  return { kind: "course.build" };
}

export function courseDiffCommand(): CourseDiffCommand {
  return { kind: "course.diff" };
}

export function courseTestCommand(): CourseTestCommand {
  return { kind: "course.test" };
}

export function coursePublishCommand(): CoursePublishCommand {
  return { kind: "course.publish" };
}

export function inspectCommand(): InspectCommand {
  return { kind: "inspect" };
}
