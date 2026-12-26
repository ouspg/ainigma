import { z } from "zod";
import type { Usage } from "./lifecycle.ts";

export const codexVersion = "0.171.0";
// Shared with `crates/ainigma-range-api/src/tool_calling.rs` and checked
// against `cyber-range/openapi.json` in `model.test.ts`.
export const maxInferenceMessages = 128;
export const maxInferenceTools = 16;
export const maxToolCalls = 32;
export const maxMessageBytes = 32 * 1024;
export const maxContentBytes = 32 * 1024;
export const maxThinkingBytes = 256 * 1024;
export const maxReasoningItems = 16;
export const maxEncryptedReasoningBytes = 256 * 1024;
export const maxInferenceRequestBytes = 896 * 1024;
export const maxInferenceRequestFrame = 1024 * 1024;
// Match the 2 MiB Range API and HTTP client completion ceiling so escaped
// 256 KiB reasoning + text + tool calls never fail framing after passing HTTP.
export const maxInferenceResponseFrame = 2 * 1024 * 1024;
export const maxPlanFrameBytes = 1536 * 1024;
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
  readonly reasoning_items?: readonly ReasoningItem[];
  readonly tool_calls?: readonly ToolCall[];
  readonly usage: Usage;
};

// MCP-style tool definitions and calls. The runner API translates these to and
// from provider-native function calling without exposing provider details.
const toolNameSchema = z.string().regex(/^[a-z][a-z0-9_-]{0,63}$/);
const toolCallIdSchema = z.string().regex(/^[A-Za-z0-9][A-Za-z0-9._:-]{0,127}$/);
export const reasoningItemSchema = z.strictObject({
  id: toolCallIdSchema.optional(),
  encrypted_content: z
    .string()
    .min(1)
    .max(maxEncryptedReasoningBytes)
    .regex(/^[\x21-\x7e]+$/),
});
export type ReasoningItem = Readonly<z.output<typeof reasoningItemSchema>>;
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
    content: z.string().min(1).max(maxMessageBytes),
  }),
  z.strictObject({
    role: z.literal("user"),
    content: z.string().min(1).max(maxMessageBytes),
  }),
  z.strictObject({
    role: z.literal("assistant"),
    content: z.string().max(maxMessageBytes).optional(),
    thinking: z.string().min(1).max(maxThinkingBytes).optional(),
    reasoning_items: z.array(reasoningItemSchema).min(1).max(maxReasoningItems).optional(),
    tool_calls: z.array(toolCallSchema).min(1).max(maxToolCalls).optional(),
  }),
  z.strictObject({
    role: z.literal("tool"),
    tool_call_id: toolCallIdSchema,
    content: z.string().max(maxMessageBytes),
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
  messages: z.array(inferenceMessageSchema).min(1).max(maxInferenceMessages),
  tools: z.array(toolDefinitionSchema).min(1).max(maxInferenceTools),
});
export type ChatRequest = Readonly<{
  messages: readonly InferenceMessage[];
  tools: readonly ToolDefinition[];
}>;

export const chatResponseSchema = z
  .strictObject({
    text: z.string().max(maxContentBytes),
    thinking: z.string().max(maxThinkingBytes).optional(),
    reasoning_items: z.array(reasoningItemSchema).min(1).max(maxReasoningItems).optional(),
    tool_calls: z.array(toolCallSchema).min(1).max(maxToolCalls).optional(),
  })
  .refine(
    (reply) => reply.text.length > 0 || (reply.tool_calls?.length ?? 0) > 0,
    "Model reply requires text or tool calls",
  );

export const modelFailureSchema = z.strictObject({
  // Only an explicit delay allows replay. Zero uses the harness backoff alone.
  retry_after_seconds: z.uint32().nullable().optional(),
  error: z
    .string()
    .trim()
    .min(1)
    .max(2000)
    .refine((value) => !value.includes("\0")),
});
export type ModelFailure = Readonly<z.output<typeof modelFailureSchema>>;
