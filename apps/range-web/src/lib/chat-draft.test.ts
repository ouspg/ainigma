import { describe, expect, it } from "vite-plus/test";

import { createDraft, dispatch } from "./chat-draft.ts";
import { resolveChat } from "./chat-intents.ts";
import type { Configuration, HarnessTool } from "./evaluation-plan.ts";

const alphaConfiguration: Configuration = {
  provider: "alpha",
  model: "shared",
  harness: "one",
  tool_calling: "openai_chat",
  repetitions: 1,
  timeout_seconds: 10,
};

function availableCatalog(): Parameters<typeof createDraft>[0] {
  const model = {
    id: "shared",
    name: "Shared",
    default_effort: null,
    is_default: true,
    tool_calling: ["openai_chat" as const],
  };
  return {
    providers: [
      {
        id: "alpha",
        name: "Alpha",
        status: "discovered",
        models: [{ ...model, efforts: ["high"] }],
      },
      {
        id: "beta",
        name: "Beta",
        status: "discovered",
        models: [{ ...model, default_effort: "low", efforts: ["low"] }],
      },
      { id: "offline", name: "Offline", status: "sign_in_required", models: [] },
    ],
    harnesses: [
      { id: "one", name: "One", provider_ids: ["alpha"] },
      { id: "missing", name: "Missing", provider_ids: ["alpha"], available: false },
      { id: "both", name: "Both", provider_ids: ["alpha", "beta"] },
    ],
  };
}

function setup() {
  return createDraft(availableCatalog());
}

function ref(draft: ReturnType<typeof setup>, label: string) {
  const item = Object.values(draft.choices())
    .flat()
    .find((entry) => entry.label === label);
  if (!item) throw new Error("Missing test option " + label);
  return item.ref;
}

describe("operator setup draft", () => {
  it("omits unavailable harnesses from the evaluation picker and chat", () => {
    expect(
      setup()
        .choices()
        .harness.map((h) => h.label),
    ).toEqual(["One", "Both"]);
  });
  it("rechecks saved configurations against the available models, harnesses and efforts", () => {
    const draft = setup();
    const base = alphaConfiguration;
    expect(draft.supports(base)).toBe(true);
    expect(draft.supports({ ...base, effort: "high" })).toBe(true);
    expect(draft.supports({ ...base, effort: "low" })).toBe(false);
    expect(draft.supports({ ...base, provider: "beta" })).toBe(false);
    expect(draft.supports({ ...base, harness: "missing" })).toBe(false);
    expect(draft.supports({ ...base, model: "removed" })).toBe(false);
    const { tool_calling: _toolCalling, ...withoutToolCalling } = base;
    expect(draft.supports(withoutToolCalling)).toBe(false);
  });

  it("restores a saved configuration to current picker references", () => {
    const draft = setup();
    draft.choose("harness", ref(draft, "One"));
    expect(draft.canUndo).toBe(true);

    expect(
      draft.restore({
        ...alphaConfiguration,
        provider: "beta",
        harness: "both",
        effort: "low",
        tools: ["shell", "http"],
      }),
    ).toBe(true);
    expect(draft.selected).toEqual({
      model: ref(draft, "Shared (Beta)"),
      harness: ref(draft, "Both"),
      effort: ref(draft, "low"),
      tool_calling: ref(draft, "OpenAI Chat Completions tools"),
    });
    expect(draft.tools).toEqual(["http", "shell"]);
    expect(draft.canUndo).toBe(false);
    expect(draft.settings.effort).toBe("low");

    expect(draft.restore(alphaConfiguration)).toBe(true);
    expect(draft.selected.effort).toBe(ref(draft, "Provider default"));
    expect(draft.settings.effort).toBeUndefined();
    expect(draft.tools).toEqual(["http"]);

    draft.choose("effort", ref(draft, "high"));
    expect(draft.restore(undefined)).toBe(true);
    expect(draft.selected).toEqual(setup().selected);
    expect(draft.tools).toEqual(["http"]);
    expect(draft.canUndo).toBe(false);
  });

  it("clears the picker when any saved option is unavailable", () => {
    const draft = setup();
    const { tool_calling: _toolCalling, ...legacyConfiguration } = alphaConfiguration;
    for (const configuration of [
      { ...alphaConfiguration, provider: "beta" },
      { ...alphaConfiguration, effort: "low" },
      { ...alphaConfiguration, harness: "missing" },
      { ...alphaConfiguration, tools: [] },
      legacyConfiguration,
    ]) {
      expect(draft.restore(alphaConfiguration)).toBe(true);
      draft.setTool("shell", true);
      expect(draft.supports(configuration)).toBe(false);
      expect(draft.canUndo).toBe(true);
      expect(draft.restore(configuration)).toBe(false);
      expect(draft.selected).toEqual(setup().selected);
      expect(draft.tools).toEqual(["http"]);
      expect(draft.canUndo).toBe(false);
    }
  });

  it("retains a partial selection on refresh with new tab-local references", () => {
    const draft = setup();
    const oldHarness = ref(draft, "Both");
    draft.choose("harness", oldHarness);
    draft.setTool("shell", true);

    const refreshed = createDraft(availableCatalog(), draft.settings);
    expect(refreshed.settings).toEqual(draft.settings);
    expect(refreshed.selected.harness).not.toBe(oldHarness);
    expect(refreshed.selected.harness).toBe(ref(refreshed, "Both"));
    expect(refreshed.choose("harness", oldHarness)).toBeUndefined();
    expect(refreshed.canUndo).toBe(false);
  });

  it("refreshes a complete selection even after the displayed names change", () => {
    const draft = setup();
    expect(draft.restore({ ...alphaConfiguration, effort: "high", tools: ["shell"] })).toBe(true);

    const catalog = availableCatalog();
    for (const provider of catalog.providers) {
      provider.name += " renamed";
      for (const model of provider.models) model.name += " renamed";
    }
    for (const harness of catalog.harnesses) harness.name += " renamed";
    const refreshed = createDraft(catalog, draft.settings);
    expect(refreshed.settings).toEqual(draft.settings);
    expect(refreshed.selected).toEqual({
      model: ref(refreshed, "Shared renamed (Alpha renamed)"),
      harness: ref(refreshed, "One renamed"),
      effort: ref(refreshed, "high"),
      tool_calling: ref(refreshed, "OpenAI Chat Completions tools"),
    });
  });

  it("clears a refreshed selection when a previously chosen option has disappeared", () => {
    const draft = setup();
    expect(draft.restore({ ...alphaConfiguration, effort: "high" })).toBe(true);

    const catalog = availableCatalog();
    for (const provider of catalog.providers)
      for (const model of provider.models) model.efforts = [];
    const refreshed = createDraft(catalog, draft.settings);
    expect(refreshed.selected).toEqual(setup().selected);
    expect(refreshed.canUndo).toBe(false);
  });
  it("makes the billed model identifiable when provider display names collide", () => {
    const models = ["one", "two"].map((id) => ({
      id,
      name: "Shared",
      default_effort: null,
      is_default: false,
      efforts: [],
    }));
    const draft = createDraft({
      providers: [{ id: "alpha", name: "Alpha", status: "discovered", models }],
      harnesses: [],
    });
    expect(draft.choices().model.map((item) => item.label)).toEqual([
      "Shared (Alpha) (alpha one)",
      "Shared (Alpha) (alpha two)",
    ]);
    expect(resolveChat("Use shared", draft.choices())).toBeUndefined();
  });
  it("disambiguates identical model IDs across subscriptions without changing the engine", () => {
    const draft = setup();
    expect(resolveChat("Use shared", draft.choices())).toBeUndefined();
    const alpha = ref(draft, "Shared (Alpha)");
    expect(resolveChat("Use alpha shared", draft.choices())).toEqual({
      intent: "choose_model",
      ref: alpha,
    });
    const beta = ref(draft, "Shared (Beta)");
    draft.choose("model", beta);
    expect(draft.engine(alpha)).toEqual({
      provider: "alpha",
      model: "shared",
      label: "Shared (Alpha)",
    });
    expect(draft.selected.model).toBe(beta);
  });

  it("drops incompatible options and restores the entire previous selection on undo", () => {
    const draft = setup();
    draft.choose("model", ref(draft, "Shared (Alpha)"));
    const high = ref(draft, "high");
    const harness = ref(draft, "One");
    draft.choose("harness", harness);
    draft.choose("effort", high);
    expect(draft.settings).toEqual({
      provider: "alpha",
      model: "shared",
      harness: "one",
      effort: "high",
      tool_calling: "openai_chat",
      tools: ["http"],
    });
    const previous = draft.selected;
    const beta = ref(draft, "Shared (Beta)");
    draft.choose("model", beta);
    expect(draft.selected).toEqual({
      model: beta,
      effort: ref(draft, "Provider default (low)"),
      harness: "",
      tool_calling: ref(draft, "OpenAI Chat Completions tools"),
    });
    expect(draft.choose("effort", high)).toBeUndefined();
    expect(draft.choose("harness", harness)).toBeUndefined();
    draft.undo();
    expect(draft.selected).toEqual(previous);
    expect(draft.settings).toEqual({
      provider: "alpha",
      model: "shared",
      harness: "one",
      effort: "high",
      tool_calling: "openai_chat",
      tools: ["http"],
    });
    expect(draft.canUndo).toBe(false);
  });

  it("configures harness tools independently and restores them on undo", () => {
    const draft = setup();
    expect(draft.tools).toEqual(["http"]);
    draft.setTool("shell", true);
    expect(draft.tools).toEqual(["http", "shell"]);
    expect(draft.settings.tools).toEqual(["http", "shell"]);
    const chosen = draft.selected;
    draft.setTool("http", false);
    expect(draft.tools).toEqual(["shell"]);
    expect(draft.settings.tools).toEqual(["shell"]);
    draft.undo();
    expect(draft.selected).toEqual(chosen);
    expect(draft.tools).toEqual(["http", "shell"]);
    draft.setTool("http", false);
    draft.setTool("shell", false);
    expect(draft.tools).toEqual([]);
    for (const tools of [[], ["http", "http"], ["browser"]] as unknown as HarnessTool[][]) {
      expect(
        draft.supports({
          provider: "alpha",
          model: "shared",
          harness: "one",
          tool_calling: "openai_chat",
          tools,
          repetitions: 1,
          timeout_seconds: 10,
        }),
      ).toBe(false);
    }
  });

  it("rejects cross-field, stale and cross-tab references and mismatched tools", () => {
    const draft = setup();
    const foreign = ref(setup(), "Shared (Alpha)");
    expect(draft.engine(foreign)).toBeUndefined();
    expect(draft.choose("model", foreign)).toBeUndefined();
    expect(draft.choose("harness", ref(draft, "Shared (Alpha)"))).toBeUndefined();
    const command = { intent: "choose_harness", ref: ref(draft, "Both") } as const;
    expect(dispatch(draft, command, "navigate")).toBeUndefined();
    expect(dispatch(draft, { intent: "navigate_releases" }, "choose")).toBeUndefined();
    expect(draft.canUndo).toBe(false);
    expect(dispatch(draft, command, "choose")).toEqual({
      kind: "reply",
      detail: "Harness set to Both.",
    });
    expect(draft.selected.harness).toBe(command.ref);
    draft.choose("model", ref(draft, "Shared (Beta)"));
    expect(draft.selected.harness).toBe(command.ref);
  });

  it("opens the scoreboard for the overview navigation intent", () => {
    expect(dispatch(setup(), { intent: "navigate_overview" }, "navigate")).toEqual({
      kind: "navigate",
      hash: "#scoreboard",
    });
  });

  it("uses the provider default after choosing a model and restores an explicit level on undo", () => {
    const draft = setup();
    expect(draft.choices().effort).toEqual([]);
    draft.choose("model", ref(draft, "Shared (Alpha)"));
    const defaultEffort = ref(draft, "Provider default");
    expect(draft.selected.effort).toBe(defaultEffort);
    expect(draft.settings.effort).toBeUndefined();
    const high = ref(draft, "high");
    draft.choose("effort", high);

    const request = resolveChat("Set reasoning effort to provider default", draft.choices());
    expect(request).toEqual({ intent: "choose_effort", ref: defaultEffort });
    expect(request && dispatch(draft, request, "choose")).toEqual({
      kind: "reply",
      detail: "Thinking level set to Provider default.",
    });
    expect(draft.selected.effort).toBe(defaultEffort);
    expect(draft.settings.effort).toBeUndefined();
    draft.undo();
    expect(draft.selected.effort).toBe(high);
    expect(draft.settings.effort).toBe("high");
  });

  it("keeps compatible choices and treats an explicit default value as an override", () => {
    const draft = createDraft({
      providers: [
        {
          id: "chatgpt",
          name: "ChatGPT",
          status: "discovered",
          models: [
            {
              id: "test-model",
              name: "Test model",
              default_effort: "medium",
              efforts: ["medium", "high"],
              is_default: true,
              tool_calling: ["openai_chat" as const],
            },
          ],
        },
      ],
      harnesses: [
        { id: "ainigma-acp-v2", name: "Ainigma", provider_ids: ["chatgpt"] },
        { id: "codex", name: "Codex", provider_ids: ["chatgpt"] },
        { id: "custom", name: "Custom", provider_ids: ["chatgpt"] },
      ],
    });
    draft.choose("harness", ref(draft, "Ainigma"));
    expect(draft.settings.model).toBeUndefined();
    draft.choose("model", ref(draft, "Test model (ChatGPT)"));
    expect(draft.selected.effort).toBe(ref(draft, "Provider default (medium)"));
    expect(draft.settings.effort).toBeUndefined();

    draft.choose("effort", ref(draft, "medium"));
    draft.choose("harness", ref(draft, "Codex"));
    expect(draft.settings).toMatchObject({
      provider: "chatgpt",
      model: "test-model",
      harness: "codex",
      effort: "medium",
      tool_calling: "openai_chat",
    });

    draft.choose("harness", ref(draft, "Custom"));
    expect(draft.settings.harness).toBe("custom");
    draft.setTool("shell", true);
    expect(draft.settings).toMatchObject({
      provider: "chatgpt",
      model: "test-model",
      harness: "custom",
      effort: "medium",
      tool_calling: "openai_chat",
      tools: ["http", "shell"],
    });
  });
});
