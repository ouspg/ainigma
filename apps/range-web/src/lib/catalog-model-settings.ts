import type { components } from "@ainigma/range-client";

import { form, input, message, required } from "./dom.ts";

type Model = components["schemas"]["CatalogModel"];
type ModelDefaults = NonNullable<Model["defaults"]>;
type ConfigureModel = Extract<
  components["schemas"]["CompatibleCommand"],
  { action: "configure_model" }
>;

const numericFields = [
  "max_completion_tokens",
  "max_tokens",
  "temperature",
  "top_p",
  "frequency_penalty",
  "presence_penalty",
  "seed",
  "top_logprobs",
] as const satisfies readonly (keyof ModelDefaults)[];
export const verbosity = ["low", "medium", "high"] as const;
export const serviceTiers = ["auto", "default", "flex", "scale", "priority", "fast"] as const;

const modelFeedback = "compatible-model-message";

function thinkingLevels(value: string) {
  const efforts = value.trim() ? value.split(",").map((effort) => effort.trim()) : [];
  if (
    efforts.length <= 16 &&
    new Set(efforts).size === efforts.length &&
    efforts.every((effort) => /^[a-z0-9][a-z0-9_-]{0,31}$/.test(effort))
  )
    return efforts;
  return undefined;
}

function stopSequences(value: unknown): value is string[] {
  const encoder = new TextEncoder();
  return (
    Array.isArray(value) &&
    value.length > 0 &&
    value.length <= 4 &&
    value.every(
      (entry) =>
        typeof entry === "string" &&
        entry.length > 0 &&
        !entry.includes("\0") &&
        encoder.encode(entry).length <= 256,
    )
  );
}

function logitBias(value: unknown): value is Record<string, number> {
  if (!value || typeof value !== "object" || Array.isArray(value)) return false;
  const entries = Object.entries(value);
  return (
    entries.length > 0 &&
    entries.length <= 128 &&
    entries.every(
      ([token, bias]) =>
        /^(?:0|[1-9][0-9]{0,9})$/.test(token) &&
        Number(token) <= 4294967295 &&
        typeof bias === "number" &&
        bias >= -100 &&
        bias <= 100,
    )
  );
}

function jsonField(value: string): unknown {
  try {
    return JSON.parse(value);
  } catch {
    return undefined;
  }
}

export function setupModelSettings(canEdit: () => boolean, save: (body: ConfigureModel) => void) {
  const dialog = required("compatible-model-dialog", HTMLDialogElement);
  const settings = form("compatible-model-form");
  const model = required("compatible-settings-model", HTMLSelectElement);
  const levels = input("compatible-efforts");
  const advanced = required("compatible-model-advanced", HTMLDetailsElement);
  let endpoint:
    | { profile: string; revision: ConfigureModel["expected_revision"]; models: Model[] }
    | undefined;

  function field<T extends HTMLInputElement | HTMLSelectElement | HTMLTextAreaElement>(
    name: Extract<keyof ModelDefaults, string>,
    type: new () => T,
  ) {
    const control = settings.elements.namedItem(name);
    if (!(control instanceof type)) throw new Error(`Missing model settings field ${name}`);
    return control;
  }

  const reasoning = field("reasoning_effort", HTMLSelectElement);
  function showEffortChoices(efforts: string[], selected: string) {
    const options = [new Option("Provider default", "")];
    options.push(...efforts.map((value) => new Option(value, value)));
    if (selected && !efforts.includes(selected))
      options.push(new Option(`${selected} (add to thinking levels)`, selected));
    reasoning.replaceChildren(...options);
    reasoning.value = selected;
  }

  function showModel() {
    const selected = endpoint?.models.find((candidate) => candidate.id === model.value);
    settings.reset();
    model.value = selected?.id ?? "";
    levels.value = selected?.efforts.join(", ") ?? "";
    const defaults = selected?.defaults;
    showEffortChoices(selected?.efforts ?? [], defaults?.reasoning_effort ?? "");
    for (const [name, value] of Object.entries(defaults ?? {})) {
      const control = settings.elements.namedItem(name);
      if (
        control instanceof HTMLInputElement ||
        control instanceof HTMLSelectElement ||
        control instanceof HTMLTextAreaElement
      )
        control.value = typeof value === "object" ? JSON.stringify(value) : String(value);
    }
    message(modelFeedback, "");
  }

  function open(profile: string, revision: ConfigureModel["expected_revision"], models: Model[]) {
    endpoint = { profile, revision, models };
    model.replaceChildren(...models.map(({ name, id }) => new Option(name, id)));
    advanced.open = false;
    showModel();
    dialog.showModal();
  }

  function close() {
    dialog.close();
    endpoint = undefined;
  }

  function invalid(control: HTMLElement, hint: string) {
    if (advanced.contains(control)) advanced.open = true;
    message(modelFeedback, hint, "error");
    control.focus();
  }

  model.addEventListener("change", showModel);
  levels.addEventListener("input", () => {
    const efforts = thinkingLevels(levels.value);
    if (efforts) showEffortChoices(efforts, reasoning.value);
  });
  required("compatible-model-cancel", HTMLButtonElement).addEventListener("click", close);
  dialog.addEventListener("close", () => {
    if (dialog.open) return;
    endpoint = undefined;
    model.replaceChildren();
    showModel();
  });
  settings.addEventListener(
    "invalid",
    ({ target }) => {
      if (target instanceof HTMLElement && advanced.contains(target)) advanced.open = true;
    },
    true,
  );

  settings.addEventListener("submit", (event) => {
    event.preventDefault();
    if (!dialog.open || !endpoint || !canEdit()) return;
    const efforts = thinkingLevels(levels.value);
    if (!efforts) {
      invalid(
        levels,
        "Enter up to 16 different levels, using lowercase letters, numbers, hyphens or underscores.",
      );
      return;
    }

    const defaults: ModelDefaults = {};
    for (const name of numericFields) {
      const value = field(name, HTMLInputElement).valueAsNumber;
      if (Number.isFinite(value)) defaults[name] = value;
    }
    if (reasoning.value) {
      if (!efforts.includes(reasoning.value)) {
        invalid(reasoning, "Choose a default from the available thinking levels.");
        return;
      }
      defaults.reasoning_effort = reasoning.value;
    }
    if (defaults.max_completion_tokens !== undefined && defaults.max_tokens !== undefined) {
      invalid(field("max_tokens", HTMLInputElement), "Enter a single token limit.");
      return;
    }
    const selectedVerbosity = field("verbosity", HTMLSelectElement).value;
    const selectedTier = field("service_tier", HTMLSelectElement).value;
    const verbosityValue = verbosity.find((value) => value === selectedVerbosity);
    const tierValue = serviceTiers.find((value) => value === selectedTier);
    if (verbosityValue) defaults.verbosity = verbosityValue;
    if (tierValue) defaults.service_tier = tierValue;

    const logprobs = field("logprobs", HTMLSelectElement).value;
    if (logprobs) defaults.logprobs = logprobs === "true";
    if (defaults.top_logprobs !== undefined && defaults.logprobs !== true) {
      invalid(
        field("logprobs", HTMLSelectElement),
        "Enable log probabilities to set a top log probabilities count.",
      );
      return;
    }
    const cacheKey = field("prompt_cache_key", HTMLInputElement);
    if (cacheKey.value) {
      if (!/^[!-~]{1,64}$/.test(cacheKey.value)) {
        invalid(cacheKey, "Enter up to 64 visible ASCII characters with no spaces.");
        return;
      }
      defaults.prompt_cache_key = cacheKey.value;
    }

    const stop = field("stop", HTMLTextAreaElement);
    if (stop.value.trim()) {
      const value = jsonField(stop.value);
      if (!stopSequences(value)) {
        invalid(stop, 'Enter a JSON array with one to four short strings, such as ["END"].');
        return;
      }
      defaults.stop = value;
    }
    const bias = field("logit_bias", HTMLTextAreaElement);
    if (bias.value.trim()) {
      const value = jsonField(bias.value);
      if (!logitBias(value)) {
        invalid(
          bias,
          'Enter a JSON object with up to 128 token IDs and biases from -100 to 100, such as {"50256": -100}.',
        );
        return;
      }
      defaults.logit_bias = value;
    }
    save({
      action: "configure_model",
      profile: endpoint.profile,
      ...(endpoint.revision ? { expected_revision: endpoint.revision } : {}),
      model: model.value,
      efforts,
      defaults,
    });
  });

  return { dialog, open, close };
}
