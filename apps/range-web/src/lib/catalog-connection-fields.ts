import type { components } from "@ainigma/range-client";

import { element, input, message, required } from "./dom.ts";

type ConnectionSettings = components["schemas"]["CompatibleProfile"]["connection"];
type HeaderRow = {
  name: HTMLInputElement;
  value: HTMLInputElement;
  removal: HTMLInputElement;
};

const maxHeaders = 16;
const connectionId = /^[a-zA-Z0-9][a-zA-Z0-9._-]{0,127}$/;
const headerName = /^[a-zA-Z0-9][a-zA-Z0-9-]{0,63}$/;
const headerValue = /^[!-~](?:[ -~]{0,2046}[!-~])?$/;

export function setupConnectionFields(id: string, feedback: string) {
  const details = required(id, HTMLDetailsElement);
  const defaultExpanded = details.open;
  const organization = input(`${id}-organization`);
  const project = input(`${id}-project`);
  const list = element(`${id}-headers`);
  const add = required(`${id}-add-header`, HTMLButtonElement);
  const template = required("compatible-header-template", HTMLTemplateElement);
  const rows: HeaderRow[] = [];

  function addRow(savedName?: string) {
    const fragment = document.importNode(template.content, true);
    const container = fragment.querySelector<HTMLElement>(".catalog-header-row");
    const name = fragment.querySelector<HTMLInputElement>("[data-header-name]");
    const value = fragment.querySelector<HTMLInputElement>("[data-header-value]");
    const removeSaved = fragment.querySelector<HTMLElement>("[data-remove-saved-header]");
    const removal = removeSaved?.querySelector("input");
    const removeNew = fragment.querySelector<HTMLButtonElement>("[data-remove-new-header]");
    if (!container || !name || !value || !removeSaved || !removal || !removeNew)
      throw new Error("Missing compatible header fields");
    const row = { name, value, removal };
    if (savedName !== undefined) {
      name.value = savedName;
      name.readOnly = true;
      value.placeholder = "Keep saved value";
      value.setAttribute("aria-label", `New value for ${savedName}`);
      removeSaved.hidden = false;
      removal.setAttribute("aria-label", `Remove saved header ${savedName}`);
      removal.addEventListener("change", () => {
        if (removal.checked) value.value = "";
        value.disabled = removal.checked;
      });
      removeNew.hidden = true;
    } else {
      removeNew.addEventListener("click", () => {
        value.value = "";
        container.remove();
        rows.splice(rows.indexOf(row), 1);
        add.disabled = false;
        add.focus();
      });
    }
    rows.push(row);
    list.append(fragment);
    return row;
  }

  add.addEventListener("click", () => {
    const row = addRow();
    add.disabled = rows.filter(({ name }) => !name.readOnly).length >= maxHeaders;
    row.name.focus();
  });

  function clearValues() {
    for (const { value } of rows) value.value = "";
  }

  function reset(connection: ConnectionSettings = {}, savedHeaders: string[] = []) {
    details.open = defaultExpanded;
    organization.value = connection.org_id ?? "";
    project.value = connection.project_id ?? "";
    clearValues();
    list.replaceChildren();
    rows.length = 0;
    add.disabled = false;
    for (const name of savedHeaders) addRow(name);
  }

  function invalid(control: HTMLInputElement, hint: string) {
    details.open = true;
    message(feedback, hint, "error");
    control.focus();
  }

  function read() {
    const connection: ConnectionSettings = {};
    for (const [field, control, label] of [
      ["org_id", organization, "Organization ID"],
      ["project_id", project, "Project ID"],
    ] as const) {
      const value = control.value.trim();
      if (!value) continue;
      if (!connectionId.test(value)) {
        invalid(
          control,
          `${label} must start with a letter or number and use only letters, numbers, periods, underscores or hyphens.`,
        );
        return;
      }
      connection[field] = value;
    }

    const names = new Set<string>();
    const headers: [string, string][] = [];
    const removals: [string, null][] = [];
    for (const { name, value, removal } of rows) {
      const entered = name.value.trim();
      if (!name.readOnly && !entered && !value.value) continue;
      if (!headerName.test(entered)) {
        invalid(
          name,
          "A header name must start with a letter or number and use only letters, numbers or hyphens.",
        );
        return;
      }
      const key = entered.toLowerCase();
      if (names.has(key)) {
        invalid(name, `Enter ${key} only once. To replace a saved value, use its existing row.`);
        return;
      }
      names.add(key);
      if (removal.checked) {
        removals.push([key, null]);
        continue;
      }
      if (names.size - removals.length > maxHeaders) {
        invalid(name, "Choose up to 16 custom headers.");
        return;
      }
      if (name.readOnly && !value.value) continue;
      if (!headerValue.test(value.value)) {
        invalid(value, "Enter a header value using printable ASCII without spaces at either end.");
        return;
      }
      headers.push([key, value.value]);
    }
    return { connection, headers, removals };
  }

  return { clearValues, read, reset };
}
