import { createDraft, type Draft } from "./chat-draft.ts";
import type { ChatOption } from "./chat-intents.ts";
import { element, required } from "./dom.ts";
import { defaultHarnessTools, type Configuration } from "./evaluation-plan.ts";

function updateSelect(
  control: HTMLSelectElement,
  choices: readonly ChatOption[],
  placeholder: string,
  selected: string,
) {
  if (
    control.options[0]?.text !== placeholder ||
    control.length !== choices.length + 1 ||
    choices.some(({ ref }, index) => control.options[index + 1]?.value !== ref)
  ) {
    const prompt = new Option(placeholder, "");
    prompt.disabled = true;
    control.replaceChildren(prompt, ...choices.map(({ label, ref }) => new Option(label, ref)));
  }
  control.value = selected;
  control.disabled = choices.length === 0;
}

// Evaluations and chat both operate on this one tab-local selection.
export function setupCatalogPicker(canChoose: () => boolean, beforeEdit: () => void) {
  const undo = required("evaluation-undo", HTMLButtonElement);
  const model = required("evaluation-model", HTMLSelectElement);
  const harness = required("evaluation-harness", HTMLSelectElement);
  const effort = required("evaluation-effort", HTMLSelectElement);
  const toolCalling = required("evaluation-tool-calling", HTMLSelectElement);
  const status = element("evaluation-model-status");
  const controls = [
    ["model", model],
    ["harness", harness],
    ["effort", effort],
    ["tool_calling", toolCalling],
  ] as const;
  const toolControls = [
    ["http", required("evaluation-tool-http", HTMLInputElement)],
    ["shell", required("evaluation-tool-shell", HTMLInputElement)],
  ] as const;
  let draft: Draft | undefined;
  let priorSettings: Draft["settings"] | undefined;
  let onSelection: () => void = () => {};

  for (const [field, control] of controls) {
    control.addEventListener("change", () => {
      if (!draft || !canChoose()) return;
      beforeEdit();
      draft.choose(field, control.value);
      showSelection();
    });
  }
  for (const [tool, control] of toolControls) {
    control.addEventListener("change", () => {
      if (!draft || !canChoose()) return;
      beforeEdit();
      draft.setTool(tool, control.checked);
      showSelection();
    });
  }
  undo.addEventListener("click", () => {
    if (!draft || !canChoose()) return;
    beforeEdit();
    draft.undo();
    showSelection();
  });

  function showSelection() {
    undo.disabled = !draft?.canUndo;
    if (draft) {
      const choices = draft.choices();
      updateSelect(
        model,
        choices.model,
        choices.model.length ? "Choose a model" : "No models available",
        draft.selected.model,
      );
      updateSelect(
        harness,
        choices.harness,
        choices.harness.length ? "Choose a harness" : "No compatible harnesses",
        draft.selected.harness,
      );
      updateSelect(
        effort,
        choices.effort,
        choices.effort.length ? "Choose a thinking level" : "Choose a model first",
        draft.selected.effort,
      );
      updateSelect(
        toolCalling,
        choices.tool_calling,
        choices.tool_calling.length
          ? "Choose a tool calling mode"
          : draft.selected.model
            ? "No tool calling modes"
            : "Choose a model first",
        draft.selected.tool_calling,
      );
      status.textContent = choices.model.length
        ? ""
        : "Connect a model provider to start an evaluation.";
    } else {
      for (const [, control] of controls) {
        control.replaceChildren();
        control.disabled = true;
      }
    }
    for (const [tool, control] of toolControls) {
      control.checked = (draft?.tools ?? defaultHarnessTools).includes(tool);
      control.disabled = !draft;
    }
    onSelection();
  }

  return {
    getDraft: () => draft,
    setCatalog(catalog: Parameters<typeof createDraft>[0]) {
      draft = createDraft(catalog, priorSettings);
      priorSettings = undefined;
      return draft;
    },
    clear(preserve: boolean) {
      priorSettings = preserve ? (draft?.settings ?? priorSettings) : undefined;
      draft = undefined;
      status.textContent = "";
      showSelection();
    },
    restoreSelection(configuration: Configuration | undefined) {
      priorSettings = undefined;
      if (draft) beforeEdit();
      const restored = draft?.restore(configuration) ?? configuration === undefined;
      showSelection();
      return restored;
    },
    setStatus(text: string) {
      status.textContent = text;
    },
    showSelection,
    onSelection: (callback: () => void) => {
      onSelection = callback;
    },
  };
}
