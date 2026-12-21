import { element, required } from "./dom.ts";
import {
  configurationDescription,
  sameConfiguration,
  type Configuration,
} from "./evaluation-plan.ts";
import { count } from "./format.ts";

export function setupEvaluationComparison(
  current: () => Configuration | undefined,
  edit: (configuration: Configuration) => void,
  changed: () => void,
) {
  const add = required("evaluation-add", HTMLButtonElement);
  const replace = required("evaluation-replace", HTMLButtonElement);
  const list = element("evaluation-configurations");
  const hint = element("evaluation-configuration-hint");
  const heading = element("evaluation-editor-heading");
  let items: Configuration[] = [];
  let editing = 0;

  function matches(configuration: Configuration | undefined) {
    const active = items[editing];
    return !!active && !!configuration && sameConfiguration(active, configuration);
  }

  function sync(configuration: Configuration | undefined, maximum: number) {
    const duplicate = configuration && items.some((item) => sameConfiguration(item, configuration));
    const full = items.length >= maximum;
    add.disabled = !configuration || duplicate || full;
    add.textContent = items.length ? "Add as variant" : "Keep for comparison";
    replace.hidden = !items.length || !!duplicate;
    replace.disabled = !configuration;
    replace.textContent = "Save changes";
    heading.textContent = items.length
      ? `Editing configuration ${count(editing + 1)}`
      : "Configuration settings";
    for (const [index, row] of Array.from(list.children).entries()) {
      row.toggleAttribute("data-editing", index === editing);
      const button = row.querySelector("button");
      if (index === editing) button?.setAttribute("aria-current", "true");
      else button?.removeAttribute("aria-current");
    }
    if (!items.length) {
      hint.textContent = "Keep these settings to compare them with another configuration.";
    } else if (duplicate && !matches(configuration)) {
      hint.textContent =
        "These edits match an existing configuration. Edit a different setting or reload a configuration.";
    } else if (matches(configuration)) {
      hint.textContent = full
        ? `Configuration limit reached (${count(maximum)}). Edit or remove a configuration to make changes.`
        : "Change a setting and add it as a variant to compare configurations.";
    } else {
      hint.textContent = full
        ? "Save your edits or remove a configuration to add a variant."
        : "Save edits to this configuration or keep them as a new variant.";
    }
  }

  function render() {
    list.hidden = !items.length;
    list.replaceChildren();
    for (const [index, item] of items.entries()) {
      const row = document.createElement("li");
      const content = document.createElement("div");
      const name = document.createElement("strong");
      name.className = "evaluation-engine";
      name.textContent = `${count(index + 1)}. ${item.model}`;
      const metadata = document.createElement("p");
      metadata.className = "hint evaluation-engine";
      metadata.textContent = configurationDescription(item);
      content.append(name, metadata);
      const actions = document.createElement("div");
      actions.className = "button-row";
      for (const action of ["Edit", "Remove"]) {
        const button = document.createElement("button");
        button.type = "button";
        button.className = "button secondary compact";
        button.textContent = action;
        button.setAttribute("aria-label", `${action} configuration ${index + 1}, ${item.model}`);
        button.addEventListener("click", () => {
          if (action === "Edit") {
            editing = index;
            edit(item);
            element("evaluation-model").focus();
            return;
          }
          const removedActive = editing === index;
          items.splice(index, 1);
          if (editing > index || editing === items.length) editing = Math.max(0, editing - 1);
          render();
          const next = items[editing];
          if (removedActive && next) edit(next);
          changed();
          const focus = list.children[Math.min(index, items.length - 1)]?.querySelector("button");
          (focus ?? add).focus();
        });
        actions.append(button);
      }
      row.append(content, actions);
      list.append(row);
    }
  }

  function set(configurations: Configuration[]) {
    items = configurations.slice();
    editing = 0;
    render();
  }

  add.addEventListener("click", () => {
    const configuration = current();
    if (add.disabled || !configuration) return;
    editing = items.push(configuration) - 1;
    render();
    changed();
    list.querySelector<HTMLButtonElement>("li:last-child button")?.focus();
  });
  replace.addEventListener("click", () => {
    const configuration = current();
    if (replace.disabled || replace.hidden || !configuration) return;
    items[editing] = configuration;
    render();
    changed();
    list.children[editing]?.querySelector("button")?.focus();
  });

  return {
    set,
    sync,
    matches,
    get items() {
      return items;
    },
  };
}
