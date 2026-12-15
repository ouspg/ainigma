import { z } from "zod";
import type { Usage } from "./lifecycle.ts";

export const codexVersion = "0.171.0";
export const catalogId = z.string().regex(/^[a-z0-9][a-z0-9._-]{0,63}$/);
export const reasoningEffort = z.string().regex(/^[a-z0-9][a-z0-9_-]{0,31}$/);
export const modelSelection = z.strictObject({
  model: catalogId,
  effort: reasoningEffort.optional(),
});
export type ModelSelection = Readonly<z.infer<typeof modelSelection>>;

/** The only information a model provider receives is the public prompt. */
export interface ModelProvider {
  readonly id: string;
  readonly effort?: string;
  infer(prompt: string, signal: AbortSignal): Promise<ModelResponse>;
}

export type ModelResponse = {
  readonly text: string;
  readonly usage: Usage;
};
