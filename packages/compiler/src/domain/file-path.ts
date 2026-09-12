import { z } from "zod";

import { err, ok, type Result } from "./result.ts";

export const filePathSchema = z
  .string()
  .min(1, "The file path is empty.")
  .refine((value) => !value.includes("\0"), "The file path contains a NUL byte.")
  .brand<"FilePath">();

export type FilePath = z.output<typeof filePathSchema>;

export type FilePathError = {
  readonly message: string;
};

export function parseFilePath(value: string): Result<FilePath, FilePathError> {
  const parsed = filePathSchema.safeParse(value);
  if (!parsed.success) {
    return err({ message: parsed.error.issues[0]?.message ?? "Invalid file path." });
  }

  return ok(parsed.data);
}
