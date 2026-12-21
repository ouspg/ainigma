import type { components } from "@ainigma/range-client";
import { refreshSection } from "../dom.ts";
import { count } from "../format.ts";
import { dollars, estimateTokenPrice, type TokenPrice } from "./estimate.ts";

type Trial = Pick<
  components["schemas"]["EvaluationTrial"],
  "run_id" | "deleted" | "status" | "pricing"
>;
type PriceReport = { status: Trial["status"]; pricing?: Trial["pricing"] };

export function reportPrice({ pricing, status }: PriceReport): TokenPrice {
  if (!pricing) return { kind: "unavailable", reason: "No recorded rate and usage evidence." };
  const scope =
    status === "queued" || status === "running"
      ? "live"
      : status === "cancelled" || status === "expired"
        ? "interrupted"
        : "final";
  return estimateTokenPrice(pricing.card, pricing, scope);
}

function costLabel(amount: bigint, partial = false) {
  return dollars(amount) + (partial ? " (partial)" : "");
}

export function priceLabel(price: TokenPrice): string {
  return price.kind === "estimated"
    ? costLabel(price.picoUsd, !!price.partialReason)
    : "Unavailable";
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

  if (price.partialReason) {
    const note = document.createElement("p");
    note.textContent = price.partialReason;
    details.append(note);
  }
  const lines = document.createElement("ul");
  for (const { category, tokens, rate, picoUsd } of price.lines) {
    const item = document.createElement("li");
    item.textContent = `${category} · ${count(tokens)} tokens${rate === null ? "" : ` at $${rate} per million`} · ${dollars(picoUsd, "exact")}`;
    lines.append(item);
  }
  const source = document.createElement("p");
  source.textContent = `${price.source.provider} · ${price.source.tariff} · Rate revision ${price.revision}`;
  if (price.lines.length) details.append(lines);
  else {
    const pending = document.createElement("p");
    pending.textContent = "Waiting for the first token counts.";
    details.append(pending);
  }
  details.append(source);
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

export function showReportPrice(container: HTMLElement, report: PriceReport) {
  const details = priceBreakdown(reportPrice(report), "Estimated API cost");
  const existing = container.firstElementChild;
  if (existing instanceof HTMLDetailsElement) details.open = existing.open;
  const summary = details.querySelector("summary");
  if (summary) summary.dataset["refreshKey"] = "price";
  refreshSection(container, [details]);
}

export function totalTrialCost(trials: readonly Trial[]) {
  let total: bigint | undefined;
  let partial = false;
  for (const trial of trials) {
    if (!trial.deleted && !trial.run_id && trial.status === "cancelled") continue;
    const price = reportPrice(trial);
    if (trial.deleted || price.kind === "unavailable") {
      partial = true;
      continue;
    }
    if (price.partialReason) partial = true;
    total = (total ?? 0n) + price.picoUsd;
  }
  return total === undefined ? "Unavailable" : costLabel(total, partial);
}
