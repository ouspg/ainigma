/// <reference types="node" />
import assert from "node:assert/strict";
import { sourceUrls, usdRate, type ModelRates } from "../src/lib/pricing/rates.ts";

type PricingProvider = {
  provider: keyof typeof sourceUrls;
  tariff: string;
  models: readonly string[];
  parse(body: string): ModelRates[];
};

// Shift the decimal point on the source text to keep sub-cent prices exact.
function rate(value: unknown, unit: "token" | "million"): string {
  assert(typeof value === "string", "Missing token price");
  if (unit === "million") assert(value.startsWith("$"), "Expected USD per million");
  const raw = unit === "million" ? value.slice(1) : value;
  assert(/^(?:0|[1-9]\d{0,8})(?:\.\d{1,12})?$/.test(raw), "Invalid decimal price");
  const [whole, fraction = ""] = raw.split(".");
  const shift = unit === "token" ? 6 : 0;
  const integer = BigInt(whole + fraction.padEnd(shift, "0").slice(0, shift));
  const decimals = fraction.slice(shift).replace(/0+$/, "");
  const result = decimals ? `${integer}.${decimals}` : String(integer);
  assert(usdRate.test(result), "Price outside supported range or precision");
  return result;
}

export const openAI: PricingProvider = {
  provider: "chatgpt",
  tariff: "standard-short-30m",
  models: ["gpt-6.3-astra", "gpt-6.2-sol", "gpt-6.1-terra", "gpt-6-luna"],
  parse(body) {
    const [intro, section, extra] = body
      .replaceAll("\r\n", "\n")
      .split("\n### Standard pricing data\n", 3);
    assert(
      intro &&
        /(?:^|\n)[ \t]*Prices per 1M tokens\.\s+Standard\s*$/.test(intro) &&
        section &&
        extra === undefined,
      "Expected one OpenAI standard table in USD per million tokens",
    );
    const [table = ""] = section.trimStart().split("\n\n", 1);
    const [header, divider, ...rows] = table
      .split("\n")
      .map((line) => line.split("|").map((cell) => cell.trim()));
    const fields = [
      "",
      "Model",
      "Short context input",
      "Short context output",
      "Short context cached input",
      "Short context 30m write",
    ];
    assert(
      header &&
        divider?.length === header.length &&
        fields.every((name, i) => header[i] === name) &&
        divider.slice(1, -1).every((cell) => cell === "---"),
      "Unrecognized OpenAI tariff columns",
    );
    return this.models.map((model) => {
      const matches = rows.filter((row) => row[1] === model);
      const [row] = matches;
      assert(
        matches.length === 1 && row?.length === header.length,
        `Invalid OpenAI row for ${model}`,
      );
      return {
        model,
        input: rate(row[2], "million"),
        output: rate(row[3], "million"),
        cacheRead: rate(row[4], "million"),
        cacheWrite: rate(row[5], "million"),
      };
    });
  },
};

export function isRecord(value: unknown): value is Record<string, unknown> {
  return typeof value === "object" && value !== null && !Array.isArray(value);
}

export const openRouter: PricingProvider = {
  provider: "openrouter",
  tariff: "standard",
  models: ["openai/gpt-5.4-mini"],
  parse(body) {
    const catalog: unknown = JSON.parse(body);
    assert(isRecord(catalog) && Array.isArray(catalog["data"]), "Invalid OpenRouter catalog");
    const entries: unknown[] = catalog["data"];
    return this.models.map((model) => {
      const matches = entries.filter((entry) => isRecord(entry) && entry["id"] === model);
      const [entry] = matches;
      assert(matches.length === 1 && isRecord(entry), `Expected one OpenRouter entry for ${model}`);
      const pricing = entry["pricing"];
      // The Models API quotes USD per token. Reject conditional overrides and new token categories.
      const allowed = ["prompt", "completion", "input_cache_read", "web_search"];
      assert(
        isRecord(pricing) && Object.keys(pricing).every((key) => allowed.includes(key)),
        "Unsupported OpenRouter pricing",
      );
      return {
        model,
        input: rate(pricing["prompt"], "token"),
        output: rate(pricing["completion"], "token"),
        cacheRead: rate(pricing["input_cache_read"], "token"),
        cacheWrite: null,
      };
    });
  },
};

export const providers = [openAI, openRouter];
