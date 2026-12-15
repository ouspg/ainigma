import { count, timestamp } from "./format.ts";
import { dollars, type priceSummary, type TokenPrice } from "./pricing/estimate.ts";
import { sourceUrls } from "./pricing/rates.ts";

export function priceCaption(summary: ReturnType<typeof priceSummary>) {
  if (summary.kind === "mixed") return "Total unavailable across different rate cards.";
  if (!summary.runs) return "";
  if (!summary.priced) return "Total price unavailable";
  const amount = dollars(summary.picoUsd);
  if (summary.priced === summary.runs) return "Total price " + amount;
  return `Subtotal ${amount} · ${count(summary.priced)} of ${count(summary.runs)} runs priced`;
}

export function showPrice(target: HTMLElement, price: TokenPrice) {
  if (price.kind === "unavailable") {
    target.textContent = "Unavailable. " + price.reason;
    return;
  }
  const table = document.createElement("table");
  table.setAttribute("aria-label", "Estimated token price in USD");
  const header = table.createTHead().insertRow();
  for (const label of ["Category", "Tokens", "$ / 1M", "USD"]) {
    const heading = document.createElement("th");
    heading.textContent = label;
    heading.scope = "col";
    header.append(heading);
  }
  const body = table.createTBody();
  for (const line of price.lines) {
    const row = body.insertRow();
    const category = document.createElement("th");
    category.scope = "row";
    category.textContent = line.category;
    row.append(category);
    row.insertCell().textContent = count(line.tokens);
    row.insertCell().textContent = line.rate === null ? "—" : "$" + line.rate;
    row.insertCell().textContent = dollars(line.picoUsd, "exact");
  }
  const total = table.createTFoot().insertRow();
  const label = total.insertCell();
  label.colSpan = 3;
  label.textContent = "Total price";
  total.insertCell().textContent = dollars(price.picoUsd, "exact");

  const { source } = price;
  const note = document.createElement("p");
  note.className = "hint";
  const url = Object.values(sourceUrls).find((url) => url === source.url);
  if (url) {
    const link = document.createElement("a");
    link.href = url;
    link.target = "_blank";
    link.rel = "noopener noreferrer";
    link.textContent = new URL(url).hostname;
    note.append(link, " · ");
  }
  note.append(
    source.tariff === "standard-short-30m"
      ? "Standard · Short context · 30 min cache · API equivalent"
      : source.tariff,
  );
  const provenance = document.createElement("details");
  const summary = document.createElement("summary");
  summary.textContent = "Rate card " + price.revision.slice(0, 12);
  provenance.append(summary);
  for (const text of [
    "Retrieved " + timestamp(source.retrievedAt),
    "Revision SHA-256 " + price.revision,
    "Source SHA-256 " + source.digest,
  ]) {
    const line = document.createElement("p");
    line.textContent = text;
    provenance.append(line);
  }
  target.replaceChildren(table, note, provenance);
}
