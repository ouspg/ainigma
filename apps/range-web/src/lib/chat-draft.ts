import { chatTool, type components } from "@ainigma/range-client";
import type { View } from "./format.ts";
import type { ChatChoices, ChatOption, Resolved } from "./chat-intents.ts";
import {
  defaultHarnessTools,
  harnessTools,
  toolCallingLabel,
  validHarnessTools,
  type HarnessTool,
} from "./evaluation-plan.ts";

type Catalog = components["schemas"]["Catalog"];
type Field = keyof ChatChoices;
type DraftField = Field | "tool_calling";
type Selected = Readonly<Record<DraftField, string>>;
const empty: Selected = { model: "", harness: "", effort: "", tool_calling: "" };
export const chatgptProviderId = "chatgpt";

function option(label: string, ...aliases: string[]): ChatOption {
  return { ref: crypto.randomUUID(), label, aliases };
}

// This is the entire set of data from which choices may be built. References
// have meaning only inside this signed-in tab and are never sent to a provider.
export function createDraft(catalog: Pick<Catalog, "providers" | "harnesses">) {
  const models = catalog.providers.flatMap((provider) =>
    provider.status === "discovered"
      ? provider.models.map((model) => ({
          ...option(
            model.name + " (" + provider.name + ")",
            model.id,
            model.name,
            provider.id + " " + model.id,
            provider.name + " " + model.name,
          ),
          provider: provider.id,
          model: model.id,
          defaultEffort: option(
            model.default_effort === null
              ? "Provider default"
              : "Provider default (" + model.default_effort + ")",
            "Provider default",
          ),
          efforts: model.efforts.map((value) => option(value)),
          toolCalling: (model.tool_calling ?? []).map((mode) => ({
            ...option(toolCallingLabel(mode), mode),
            mode,
          })),
        }))
      : [],
  );
  // Distinct billable models can have identical display names.
  for (const group of Map.groupBy(models, (item) => item.label.toLowerCase()).values()) {
    if (group.length > 1)
      for (const item of group) item.label += " (" + item.provider + " " + item.model + ")";
  }
  const harnesses = catalog.harnesses
    .filter((item) => item.available !== false)
    .map((item) => ({
      ...option(item.name, item.id),
      id: item.id,
      providers: item.provider_ids,
    }));
  let selected = empty;
  let selectedTools: readonly HarnessTool[] = [...defaultHarnessTools];
  let previous: { selected: Selected; tools: readonly HarnessTool[] } | undefined;
  const model = () => models.find((item) => item.ref === selected.model);
  function choices(): ChatChoices & { tool_calling: readonly ChatOption[] } {
    const current = model();
    return {
      model: models,
      harness: current
        ? harnesses.filter((item) => item.providers.includes(current.provider))
        : harnesses,
      effort: current ? [current.defaultEffort, ...current.efforts] : [],
      tool_calling: current ? current.toolCalling : [],
    };
  }
  function choose(field: DraftField, ref: string) {
    const chosen = choices()[field].find((item) => item.ref === ref);
    if (!chosen) return;
    if (selected[field] !== ref) {
      previous = { selected, tools: selectedTools };
      selected = { ...selected, [field]: ref };
      if (field === "model") {
        const current = model();
        const compatible = choices().harness.some((item) => item.ref === selected.harness);
        const toolCalling =
          current?.toolCalling.find((item) => item.ref === selected.tool_calling) ??
          current?.toolCalling[0];
        selected = {
          ...selected,
          effort: current?.defaultEffort.ref ?? "",
          harness: compatible ? selected.harness : "",
          tool_calling: toolCalling?.ref ?? "",
        };
      }
    }
    return chosen.label;
  }
  function setTool(tool: HarnessTool, enabled: boolean) {
    const chosen = new Set(selectedTools);
    if (enabled) chosen.add(tool);
    else chosen.delete(tool);
    const next = harnessTools.filter((item) => chosen.has(item));
    if (
      next.length === selectedTools.length &&
      next.every((item, index) => item === selectedTools[index])
    )
      return;
    previous = { selected, tools: selectedTools };
    selectedTools = next;
  }
  function undo() {
    if (!previous) return;
    selected = previous.selected;
    selectedTools = previous.tools;
    previous = undefined;
  }
  return {
    choices,
    choose,
    setTool,
    undo,
    get tools() {
      return selectedTools;
    },
    get selected() {
      return selected;
    },
    get canUndo() {
      return previous !== undefined;
    },
    get settings() {
      const current = model();
      return {
        provider: current?.provider,
        model: current?.model,
        harness: harnesses.find((item) => item.ref === selected.harness)?.id,
        effort: current?.efforts.find((item) => item.ref === selected.effort)?.label,
        tool_calling: current?.toolCalling.find((item) => item.ref === selected.tool_calling)?.mode,
        tools: [...selectedTools],
      };
    },
    supports({
      provider,
      model,
      harness,
      effort,
      tool_calling,
      tools,
    }: components["schemas"]["EvaluationConfiguration"]) {
      return (
        validHarnessTools(tools ?? defaultHarnessTools) &&
        harnesses.some((item) => item.id === harness && item.providers.includes(provider)) &&
        models.some(
          (item) =>
            item.provider === provider &&
            item.model === model &&
            (effort === undefined || item.efforts.some((level) => level.label === effort)) &&
            tool_calling !== undefined &&
            item.toolCalling.some((choice) => choice.mode === tool_calling),
        )
      );
    },
    engine(ref: string) {
      const choice = models.find((model) => model.ref === ref);
      if (choice) return { provider: choice.provider, model: choice.model, label: choice.label };
      return undefined;
    },
  };
}

export type Draft = ReturnType<typeof createDraft>;

type Tool = components["schemas"]["ChatTool"];
type Effect = { kind: "reply"; detail?: string } | { kind: "navigate"; hash: `#${View}` };
const labels = { model: "Evaluation model", harness: "Harness", effort: "Thinking level" };

// A validated model reply can only invoke the one operation the operator
// requested. Arguments always come from the local resolver, never model text.
export function dispatch(draft: Draft, request: Resolved, tool: Tool): Effect | undefined {
  if (tool !== chatTool(request.intent)) return;
  const set = (field: Field, ref: string): Effect | undefined => {
    const value = draft.choose(field, ref);
    if (value) return { kind: "reply", detail: labels[field] + " set to " + value + "." };
    return undefined;
  };
  const list = (field: Field): Effect => {
    const choices = draft.choices()[field];
    const available = choices
      .slice(0, 12)
      .map((entry) => entry.label)
      .join(", ");
    const more = choices.length > 12 ? " See the full list in Models & harnesses." : "";
    const missing =
      field === "model"
        ? "Connect a provider to see models."
        : field === "effort"
          ? "Choose an evaluation model first."
          : "No compatible harnesses are available.";
    return { kind: "reply", detail: available ? available + "." + more : missing };
  };
  switch (request.intent) {
    case "help_overview":
    case "help_catalog":
    case "help_evaluations":
    case "help_releases":
    case "help_agents":
    case "help_run":
    case "help_standings":
    case "help_cache":
    case "help_connect":
    case "help_effort":
    case "help_usage":
    case "help_models":
    case "help_navigation":
    case "help_harnesses":
      return { kind: "reply" };
    case "options_models":
      return list("model");
    case "options_harnesses":
      return list("harness");
    case "options_efforts":
      return list("effort");
    case "choose_model":
      return set("model", request.ref);
    case "choose_harness":
      return set("harness", request.ref);
    case "choose_effort":
      return set("effort", request.ref);
    case "navigate_evaluations":
      return { kind: "navigate", hash: "#evaluations" };
    case "navigate_catalog":
      return { kind: "navigate", hash: "#catalog" };
    case "navigate_run":
      return { kind: "navigate", hash: "#run" };
    case "navigate_overview":
      return { kind: "navigate", hash: "#scoreboard" };
    case "navigate_releases":
      return { kind: "navigate", hash: "#publish" };
    case "navigate_agents":
      return { kind: "navigate", hash: "#agents" };
    case "navigate_standings":
      return { kind: "navigate", hash: "#standings" };
  }
}
