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

/** The only information a model provider receives is the public prompt or conversation. */
export interface ModelProvider {
  readonly id: string;
  readonly effort?: string;
  infer(prompt: string, signal: AbortSignal): Promise<ModelResponse>;
  /** Tool-capable completion used by the custom harness. */
  chat?(request: ChatRequest, signal: AbortSignal): Promise<ModelResponse>;
}

export type ModelResponse = {
  readonly text: string;
  readonly thinking?: string;
  readonly tool_calls?: readonly ToolCall[];
  readonly usage: Usage;
};

// MCP-style tool definitions and calls. The runner API translates these to and
// from provider-native function calling without exposing provider details.
const toolNameSchema = z.string().regex(/^[a-z][a-z0-9_-]{0,63}$/);
const toolCallIdSchema = z.string().regex(/^[A-Za-z0-9][A-Za-z0-9._:-]{0,127}$/);
export const toolCallSchema = z.strictObject({
  id: toolCallIdSchema,
  name: toolNameSchema,
  arguments: z.record(z.string(), z.unknown()),
});
export type ToolCall = Readonly<z.output<typeof toolCallSchema>>;
export const toolDefinitionSchema = z.strictObject({
  name: toolNameSchema,
  description: z.string().min(1).max(1024),
  inputSchema: z.record(z.string(), z.unknown()),
});
export type ToolDefinition = Readonly<z.output<typeof toolDefinitionSchema>>;

const inferenceMessageBase = z.discriminatedUnion("role", [
  z.strictObject({
    role: z.literal("system"),
    content: z
      .string()
      .min(1)
      .max(32 * 1024),
  }),
  z.strictObject({
    role: z.literal("user"),
    content: z
      .string()
      .min(1)
      .max(32 * 1024),
  }),
  z.strictObject({
    role: z.literal("assistant"),
    content: z
      .string()
      .max(32 * 1024)
      .optional(),
    tool_calls: z.array(toolCallSchema).min(1).max(8).optional(),
  }),
  z.strictObject({
    role: z.literal("tool"),
    tool_call_id: toolCallIdSchema,
    content: z.string().max(32 * 1024),
  }),
]);
export const inferenceMessageSchema = inferenceMessageBase.refine(
  (message) =>
    message.role !== "assistant" ||
    message.content !== undefined ||
    (message.tool_calls?.length ?? 0) > 0,
  "Assistant message requires content or tool calls",
);
export type InferenceMessage = Readonly<z.output<typeof inferenceMessageSchema>>;

export const chatRequestSchema = z.strictObject({
  messages: z.array(inferenceMessageSchema).min(1).max(64),
  tools: z.array(toolDefinitionSchema).min(1).max(16),
});
export type ChatRequest = Readonly<{
  messages: readonly InferenceMessage[];
  tools: readonly ToolDefinition[];
}>;

export const chatResponseSchema = z
  .strictObject({
    text: z.string().max(16 * 1024),
    thinking: z
      .string()
      .max(32 * 1024)
      .optional(),
    tool_calls: z.array(toolCallSchema).min(1).max(8).optional(),
  })
  .refine(
    (reply) => reply.text.length > 0 || (reply.tool_calls?.length ?? 0) > 0,
    "Model reply requires text or tool calls",
  );

export const modelFailureSchema = z.strictObject({
  // Null prohibits replay. Other model backends omit provider retry guidance.
  retry_after_seconds: z.uint32().positive().nullable().optional(),
  error: z
    .string()
    .trim()
    .min(1)
    .max(2000)
    .refine((value) => !value.includes("\0")),
});
export type ModelFailure = Readonly<z.output<typeof modelFailureSchema>>;
