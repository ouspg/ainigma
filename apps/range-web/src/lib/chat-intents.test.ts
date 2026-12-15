import { chatGuide } from "@ainigma/range-client";
import { describe, expect, it } from "vite-plus/test";

import { intents, resolveChat, type ChatChoices } from "./chat-intents.ts";

const choices: ChatChoices = {
  model: [{ ref: "model-ref", label: "GPT-5.3 Codex", aliases: ["gpt-5.3-codex"] }],
  harness: [
    { ref: "harness-ref", label: "Codex", aliases: ["codex"] },
    { ref: "another-harness-ref", label: "Claude Code", aliases: ["claude-code"] },
  ],
  effort: [{ ref: "effort-ref", label: "High", aliases: ["high"] }],
};

const contextualQuestions = [
  "Help",
  "What can I do here?",
  "What is this page?",
  "Explain this page",
  "How do I use this page?",
  "What should I do next?",
];

describe("restricted chat text", () => {
  it.each([
    ["How do I use this console?", "help_navigation"],
    ["What is a model?", "help_models"],
    ["How do I change the chat model?", "help_models"],
    ["What are harnesses?", "help_harnesses"],
    ["What is reasoning effort?", "help_effort"],
    ["What is the thinking level?", "help_effort"],
    ["What are token usage counters?", "help_usage"],
    ["Explain cache hits", "help_cache"],
    ["What does a cache hit mean?", "help_cache"],
    ["How do I connect a subscription?", "help_connect"],
    ["How do I connect a model?", "help_connect"],
    ["How do I get started?", "help_overview"],
    ["Explain the overview", "help_overview"],
    ["Explain the scoreboard", "help_overview"],
    ["How do I browse the catalog?", "help_catalog"],
    ["How do I use the Releases page?", "help_releases"],
    ["How do I publish a release?", "help_releases"],
    ["How do I start a run?", "help_evaluations"],
    ["How do I manage keys?", "help_agents"],
    ["How do I register an agent?", "help_agents"],
    ["How do I find a run?", "help_run"],
    ["Where can I look up a run by its ID?", "help_run"],
    ["How do I compare runs?", "help_standings"],
    ["Which models can I use?", "options_models"],
    ["What are my model options?", "options_models"],
    ["List harnesses", "options_harnesses"],
    ["Can you list the harnesses?", "options_harnesses"],
    ["Show my options for reasoning effort", "options_efforts"],
    ["List thinking levels", "options_efforts"],
    ["Open Models & harnesses", "navigate_catalog"],
    ["Take me to the Overview page", "navigate_overview"],
    ["Open Evaluations", "navigate_evaluations"],
    ["Open Scoreboard", "navigate_overview"],
    ["Please, go to   Releases.", "navigate_releases"],
    ["Go to Agents and keys", "navigate_agents"],
    ["Open Run detail", "navigate_run"],
    ["Open Standings, please!", "navigate_standings"],
  ])("resolves %s to %s", (request, intent) => {
    expect(resolveChat(request, choices)).toEqual({ intent });
  });

  it.each([
    ["overview", "help_overview"],
    ["catalog", "help_catalog"],
    ["evaluations", "help_evaluations"],
    ["publish", "help_releases"],
    ["agents", "help_agents"],
    ["run", "help_run"],
    ["standings", "help_standings"],
  ] as const)("uses the %s section for general help", (view, intent) => {
    for (const question of contextualQuestions) {
      expect(resolveChat(question, choices, view), question).toEqual({ intent });
    }
  });

  it.each(contextualQuestions)("uses navigation guidance for %s without a section", (question) => {
    expect(resolveChat(question, choices)).toEqual({ intent: "help_navigation" });
  });

  it("resolves an explicit topic even when another section is open", () => {
    expect(resolveChat("How do I manage keys?", choices, "run")).toEqual({ intent: "help_agents" });
  });

  it.each([
    ["Show me the models and select Codex", "choose_harness", "harness-ref"],
    ["Use Codex", "choose_harness", "harness-ref"],
    ["Select the Codex harness, please!", "choose_harness", "harness-ref"],
    ["Could you switch to Claude Code?", "choose_harness", "another-harness-ref"],
    ["Choose high effort", "choose_effort", "effort-ref"],
    ["Set the reasoning effort to high", "choose_effort", "effort-ref"],
    ["Set the thinking level to high", "choose_effort", "effort-ref"],
    ["Select high thinking level", "choose_effort", "effort-ref"],
    ["Set model to GPT-5.3 Codex", "choose_model", "model-ref"],
    ["Select GPT-5.3-CODEX.", "choose_model", "model-ref"],
  ])("resolves %s to a listed option reference", (request, intent, ref) => {
    expect(resolveChat(request, choices)).toEqual({ intent, ref });
  });

  it.each([
    "",
    "Codex",
    "Please do whatever is needed",
    "Can I use Codex?",
    "Use unavailable",
    "Choose Cod",
    "Use harness-ref",
    "Choose Codex model",
    "Choose high harness",
    "Use Codex or Claude Code",
    "Use Codex and choose high effort",
    "Show me the models and select Codex and start a run",
    "Go to Releases for a specific task",
    "Go to Releases. Start a run",
    "Release overview",
    "Go to https://elsewhere.invalid/releases",
    "Open #releases",
    "Explain cache hits; export logs",
    "Show me the tasks in this release",
    "Start a run",
    "Cancel a run",
    "Register an agent",
    "Revoke a key",
    "Open run 9b67f9c0-6a89-4d37-bc01-4ff1469037b7",
    "How do I find run 9b67f9c0-6a89-4d37-bc01-4ff1469037b7?",
    "Show me the models\nUse Codex",
    "Use Codex\u200b",
    "Use Cоdex",
    `Help${" ".repeat(256)}`,
  ])("declines requests outside the allowlist (%j)", (request) => {
    expect(resolveChat(request, choices)).toBeUndefined();
    expect(resolveChat(request, choices, "run")).toBeUndefined();
  });

  it("declines a label or alias shared by different choices", () => {
    const sharedAlias: ChatChoices = {
      ...choices,
      model: [{ ref: "other-model-ref", label: "Another model", aliases: ["codex"] }],
    };

    expect(resolveChat("Use Codex", sharedAlias)).toBeUndefined();
    expect(resolveChat("Use Codex model", sharedAlias)).toEqual({
      intent: "choose_model",
      ref: "other-model-ref",
    });
    expect(
      resolveChat("Use Codex harness", {
        ...sharedAlias,
        harness: [...choices.harness, { ref: "second-codex-ref", label: "CODEX", aliases: [] }],
      }),
    ).toBeUndefined();
  });

  it("resolves exact model IDs that contain a provider namespace", () => {
    const namespaced = {
      ...choices,
      model: [{ ref: "namespaced", label: "Model V1", aliases: ["org/Model-V1"] }],
    };
    expect(resolveChat("Choose model org/Model-V1", namespaced)).toEqual({
      intent: "choose_model",
      ref: "namespaced",
    });
  });

  it("declines requests whose punctuation could distinguish two labels", () => {
    const similarLabels: ChatChoices = {
      ...choices,
      harness: [...choices.harness, { ref: "punctuated-ref", label: "Codex.", aliases: [] }],
    };

    expect(resolveChat("Use Codex.", similarLabels)).toBeUndefined();
    expect(resolveChat("Use Codex., please", similarLabels)).toEqual({
      intent: "choose_harness",
      ref: "punctuated-ref",
    });
  });

  it("preserves an article that belongs to a qualified label", () => {
    const articleLabel: ChatChoices = {
      ...choices,
      model: [{ ref: "article-ref", label: "The Model", aliases: [] }],
    };

    expect(resolveChat("Set the model to The Model", articleLabel)).toEqual({
      intent: "choose_model",
      ref: "article-ref",
    });
  });

  it("provides static guidance for each approved intent", () => {
    for (const intent of intents) {
      expect(chatGuide[intent]).toMatch(/\S/);
    }
  });
});
