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
    add.textContent = items.length ? "Add variant" : "Add to comparison";
    replace.hidden = !items.length || !!duplicate;
    replace.disabled = !configuration;
    replace.textContent = "Replace configuration " + (editing + 1);
    hint.textContent = !items.length
      ? "Run the current settings or keep them to compare variants."
      : duplicate && !matches(configuration)
        ? "These settings duplicate another row. Remove the redundant row or edit a different setting."
        : duplicate
          ? full
            ? `The limit is ${count(maximum)} configurations. Edit or remove one to make changes.`
            : "Change the settings above to add a variant, or start with the listed configurations."
          : "Apply your edits or choose Edit below to reload a configuration.";
  }

  function render() {
    element("evaluation-plan-preview").hidden = !items.length;
    list.replaceChildren();
    for (const [index, item] of items.entries()) {
      const row = document.createElement("li");
      const content = document.createElement("div");
      const name = document.createElement("strong");
      name.className = "evaluation-engine";
      name.textContent = `${index + 1}. ${item.model}`;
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
