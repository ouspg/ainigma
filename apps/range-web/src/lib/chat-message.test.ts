import { describe, expect, it } from "vite-plus/test";
import type { ChatChoices } from "./chat-intents.ts";
import { messageError, modelToolRequest, rememberChat, withChatHistory } from "./chat-message.ts";

const command = {
  request_id: "00000000-0000-0000-0000-000000000001",
  provider: "compatible-sample",
  model: "test-model",
  message: "先看一下 🌱\n\tThen tell me more.",
  view: "run",
} as const;

const choices: ChatChoices = {
  model: [],
  harness: [{ ref: "current", label: "Codex", aliases: [] }],
  effort: [],
};

describe("model chat requests", () => {
  it("preserves Unicode and line breaks and sends only the declared fields", () => {
    const input = { ...command, route: "#run/private-id", intent: "choose_model" };
    const recent = [{ user: "Hello", assistant: "Hi", toolResult: "Local option name" }];
    expect(messageError(command.message)).toBe("");
    expect(withChatHistory(input, recent)).toEqual({
      ...command,
      history: [{ user: "Hello", assistant: "Hi" }],
    });
  });

  it("limits supplied Unicode code points and excludes other controls", () => {
    expect(messageError("🌱".repeat(4096))).toBe("");
    expect(messageError("🌱".repeat(4097))).toContain("4096");
    for (const control of ["\x00", "\r", "\x7f", "\x9f"]) {
      expect(messageError("Hello" + control)).toContain("unsupported");
    }
    expect(messageError("\ud800")).toContain("invalid Unicode");
  });

  it("keeps the most recent four complete pairs and bounds assistant text", () => {
    const prior = Array.from({ length: 5 }, (_, i) => ({ user: String(i), assistant: "Earlier" }));
    const next = rememberChat(prior, "Current", "🌱".repeat(1801));
    expect(next.map(({ user }) => user)).toEqual(["2", "3", "4", "Current"]);
    expect(next.at(-1)?.assistant).toBe("🌱".repeat(1800));
    expect(withChatHistory(command, prior)?.history?.map(({ user }) => user)).toEqual([
      "1",
      "2",
      "3",
      "4",
    ]);
  });

  it("drops the oldest pairs until the entire UTF-8 JSON command fits", () => {
    const full = { ...command, message: "🌱".repeat(2200) };
    const pairs = [
      { user: "🌱".repeat(1000), assistant: "🌱".repeat(1000) },
      { user: "Most recent", assistant: "Reply" },
    ];
    const result = withChatHistory(full, pairs);
    expect(result?.history).toEqual(pairs.slice(1));
    expect(new TextEncoder().encode(JSON.stringify(result)).length).toBeLessThanOrEqual(16384);
    expect(withChatHistory({ ...command, message: "🌱".repeat(4096) }, [])).toBeUndefined();
  });
});

describe("model tool requests", () => {
  it("allows fixed actions with a matching tool and intent", () => {
    expect(
      modelToolRequest(
        { tool: "navigate", intent: "navigate_catalog", text: "I can open that view." },
        "Where can I see the available models?",
        choices,
      ),
    ).toEqual({ intent: "navigate_catalog" });
    expect(
      modelToolRequest(
        { tool: "navigate", intent: "options_models", text: "Conflicting tool." },
        command.message,
        choices,
      ),
    ).toBeUndefined();
    expect(
      modelToolRequest({ tool: "reply", text: "Hello!" }, command.message, choices),
    ).toBeUndefined();
  });

  it("authorizes draft changes from an explicit current message and fresh choices", () => {
    const reply = {
      tool: "choose",
      intent: "choose_harness",
      text: "Use a different harness.",
    } as const;
    expect(modelToolRequest(reply, "Choose Codex harness", choices)).toEqual({
      intent: "choose_harness",
      ref: "current",
    });
    expect(modelToolRequest(reply, "Yes, choose it", choices)).toBeUndefined();
    expect(
      modelToolRequest(reply, "Choose Codex harness", { ...choices, harness: [] }),
    ).toBeUndefined();
    expect(
      modelToolRequest(reply, "Choose Codex harness", {
        ...choices,
        harness: [...choices.harness, { ref: "other", label: "Codex", aliases: [] }],
      }),
    ).toBeUndefined();
  });
});
