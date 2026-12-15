import type { View } from "./format.ts";

export function markCurrentRoute(route: View) {
  for (const link of document.querySelectorAll<HTMLAnchorElement>("[data-route]")) {
    if (link.dataset["route"] === route) link.setAttribute("aria-current", "page");
    else link.removeAttribute("aria-current");
  }
}

export function required<T extends HTMLElement>(id: string, type: new () => T): T {
  const match = document.getElementById(id);
  if (!(match instanceof type)) throw new Error(`Invalid console element: ${id}`);
  return match;
}

export function element(id: string) {
  return required(id, HTMLElement);
}

export function form(id: string) {
  return required(id, HTMLFormElement);
}

export function input(id: string) {
  return required(id, HTMLInputElement);
}

export function controls(id: string) {
  const fields = form(id).querySelector("fieldset");
  if (!fields) throw new Error(`Missing console fieldset: ${id}`);
  return fields;
}

type Tone = "error" | "success" | "neutral";

export function message(id: string, value: string, tone: Tone = "neutral") {
  const status = element(id);
  status.textContent = value;
  status.dataset["tone"] = tone;
}

export function routeLink(hash: string, label: string) {
  const link = document.createElement("a");
  link.href = hash;
  link.textContent = label;
  return link;
}

export function details(entries: readonly (readonly [string, string])[]) {
  return entries.map(([label, value]) => {
    const row = document.createElement("div");
    const term = document.createElement("dt");
    const detail = document.createElement("dd");
    term.textContent = label;
    detail.textContent = value;
    row.append(term, detail);
    return row;
  });
}

export function setDetails(id: string, entries: readonly (readonly [string, string])[]) {
  element(id).replaceChildren(...details(entries));
}
