import { z } from "zod";

import type { FilePath } from "./file-path.ts";

export const colorModeSchema = z.enum(["auto", "always", "never"]);

export type ColorMode = z.output<typeof colorModeSchema>;

export type Input =
  | { readonly kind: "file"; readonly path: FilePath }
  | { readonly kind: "stdin"; readonly path?: never };

export type Output =
  | {
      readonly kind: "human";
      readonly color: ColorMode;
      readonly pretty?: never;
    }
  | {
      readonly kind: "json";
      readonly pretty: boolean;
      readonly color?: never;
    };

export type CheckCommand = {
  readonly kind: "check";
  readonly input: Input;
  readonly output: Output;
};
