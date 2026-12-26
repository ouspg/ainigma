import { readFileSync } from "node:fs";
import { describe, expect, it } from "vite-plus/test";
import {
  maxContentBytes,
  maxEncryptedReasoningBytes,
  maxInferenceMessages,
  maxInferenceRequestBytes,
  maxInferenceRequestFrame,
  maxInferenceResponseFrame,
  maxInferenceTools,
  maxMessageBytes,
  maxPlanFrameBytes,
  maxReasoningItems,
  maxThinkingBytes,
  maxToolCalls,
} from "./model.ts";

describe("inference wire limits", () => {
  it("stay aligned with the generated Range OpenAPI contract", () => {
    const openapi = JSON.parse(
      readFileSync(new URL("../../../cyber-range/openapi.json", import.meta.url), "utf8"),
    ) as {
      components: {
        schemas: {
          Completion: {
            properties: {
              text: { maxLength: number };
              thinking: { maxLength: number };
              tool_calls: { maxItems: number };
            };
          };
          InferenceMessage: {
            properties: {
              content: { maxLength: number };
              thinking: { maxLength: number };
              reasoning_items: { maxItems: number };
              tool_calls: { maxItems: number };
            };
          };
          InferenceReasoningItem: {
            properties: {
              encrypted_content: { maxLength: number };
            };
          };
          EvaluationInference: {
            properties: {
              messages: { maxItems: number };
              tools: { maxItems: number };
            };
          };
        };
      };
    };
    const { Completion, InferenceMessage, InferenceReasoningItem, EvaluationInference } =
      openapi.components.schemas;
    expect(Completion.properties.text.maxLength).toBe(maxContentBytes);
    expect(Completion.properties.thinking.maxLength).toBe(maxThinkingBytes);
    expect(Completion.properties.tool_calls.maxItems).toBe(maxToolCalls);
    expect(InferenceMessage.properties.content.maxLength).toBe(maxMessageBytes);
    expect(InferenceMessage.properties.thinking.maxLength).toBe(maxThinkingBytes);
    expect(InferenceMessage.properties.reasoning_items.maxItems).toBe(maxReasoningItems);
    expect(InferenceReasoningItem.properties.encrypted_content.maxLength).toBe(
      maxEncryptedReasoningBytes,
    );
    expect(InferenceMessage.properties.tool_calls.maxItems).toBe(maxToolCalls);
    expect(EvaluationInference.properties.messages.maxItems).toBe(maxInferenceMessages);
    expect(EvaluationInference.properties.tools.maxItems).toBe(maxInferenceTools);
  });

  it("keep internal request, response, and plan frame limits consistent", () => {
    expect(maxContentBytes).toBeLessThanOrEqual(maxMessageBytes);
    expect(maxInferenceRequestBytes).toBeLessThan(maxInferenceRequestFrame);
    expect(maxThinkingBytes + maxContentBytes + 64 * 1024).toBeLessThan(maxInferenceResponseFrame);
    expect(maxInferenceResponseFrame).toBe(2 * 1024 * 1024);
    expect(maxPlanFrameBytes).toBeGreaterThan(maxInferenceRequestBytes);
  });
});
