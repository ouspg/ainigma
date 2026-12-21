import type { components } from "@ainigma/range-client";
import { refreshSection } from "../dom.ts";
import { count } from "../format.ts";
import { dollars, estimateTokenPrice, type TokenPrice } from "./estimate.ts";

type Pricing = components["schemas"]["RecordedPricing"] | null | undefined;
type Trial = Pick<components["schemas"]["EvaluationTrial"], "run_id" | "deleted" | "pricing">;

export function reportPrice(pricing: Pricing): TokenPrice {
  return pricing
    ? estimateTokenPrice(pricing.card, pricing)
    : { kind: "unavailable", reason: "No recorded rate and usage evidence." };
}

export function priceLabel(price: TokenPrice): string {
  return price.kind === "estimated" ? dollars(price.picoUsd) : "Unavailable";
}

export function priceBreakdown(price: TokenPrice, label?: string) {
  const details = document.createElement("details");
  details.className = "price-breakdown";
  const summary = document.createElement("summary");
  summary.textContent = label ? `${label} · ${priceLabel(price)}` : priceLabel(price);
  details.append(summary);
  if (price.kind === "unavailable") {
    const reason = document.createElement("p");
    reason.textContent = price.reason;
    details.append(reason);
    return details;
  }

  const lines = document.createElement("ul");
  for (const { category, tokens, rate, picoUsd } of price.lines) {
    const item = document.createElement("li");
    item.textContent = `${category} · ${count(tokens)} tokens${rate === null ? "" : ` at $${rate} per million`} · ${dollars(picoUsd, "exact")}`;
    lines.append(item);
  }
  const source = document.createElement("p");
  source.textContent = `${price.source.provider} · ${price.source.tariff} · Rate revision ${price.revision}`;
  details.append(lines, source);
  if (
    price.source.tariff === "base" &&
    /^https:\/\/models\.dev\/experimental\/v2\.0\/providers\/[^/?#]+\.json$/.test(price.source.url)
  ) {
    const basis = document.createElement("p");
    basis.textContent =
      "Equivalent API cost at models.dev base text rates. Excludes peak, long-context, and special pricing.";
    details.append(basis);
  }
  return details;
}

export function showReportPrice(container: HTMLElement, pricing: Pricing) {
  const details = priceBreakdown(reportPrice(pricing), "Estimated API cost");
  const existing = container.firstElementChild;
  if (existing instanceof HTMLDetailsElement) details.open = existing.open;
  const summary = details.querySelector("summary");
  if (summary) summary.dataset["refreshKey"] = "price";
  refreshSection(container, [details]);
}

export function totalTrialCost(trials: readonly Trial[]) {
  let total: bigint | undefined;
  for (const trial of trials) {
    if (trial.deleted) return "Unavailable";
    if (!trial.run_id) continue;
    const price = reportPrice(trial.pricing);
    if (price.kind === "unavailable") return "Unavailable";
    total = (total ?? 0n) + price.picoUsd;
  }
  return total === undefined ? "Unavailable" : dollars(total);
}
