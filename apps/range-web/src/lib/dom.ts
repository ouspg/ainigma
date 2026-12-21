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

// Keep focus and both scroll axes when a live result or usage table changes.
// Keys are local to this section and stay the same as measurements arrive.
export function refreshSection(container: HTMLElement, children: HTMLElement[]) {
  if (
    children.length === container.childNodes.length &&
    children.every((node, index) => node.isEqualNode(container.childNodes.item(index)))
  )
    return;

  const top = container.scrollTop;
  const selector = "[data-refresh-key]";
  const positions = new Map(
    Array.from(container.querySelectorAll<HTMLElement>(selector), (node) => [
      node.dataset["refreshKey"],
      { left: node.scrollLeft, top: node.scrollTop, focused: node === document.activeElement },
    ]),
  );
  container.replaceChildren(...children);
  container.scrollTop = top;
  for (const node of container.querySelectorAll<HTMLElement>(selector)) {
    const old = positions.get(node.dataset["refreshKey"]);
    if (!old) continue;
    if (old.left) node.scrollLeft = old.left;
    if (old.top) node.scrollTop = old.top;
    if (old.focused && document.activeElement === document.body)
      node.focus({ preventScroll: true });
  }
}
