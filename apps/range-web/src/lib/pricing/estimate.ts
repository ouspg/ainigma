import { usdRate, type RateCard, type RateSource } from "./rates.ts";

type Usage = {
  input_tokens: number | null;
  output_tokens: number | null;
  cache_read_tokens: number | null;
  cache_write_tokens: number | null;
  reasoning_tokens: number | null;
};

type Measurement = Usage & {
  provider: string;
  model: string;
  tariff: string;
  coverage: "final_direct" | "settled_proxy" | "incomplete";
};

type Line = {
  category: string;
  tokens: number;
  rate: string | null;
  picoUsd: bigint;
};

export type TokenPrice =
  | { kind: "unavailable"; reason: string }
  | {
      kind: "estimated";
      partialReason?: string;
      revision: string;
      source: Omit<RateSource, "models">;
      lines: readonly Line[];
      picoUsd: bigint;
    };

function unavailable(reason: string): TokenPrice {
  return { kind: "unavailable", reason };
}

// One millionth of a dollar per million tokens is one picodollar per token.
function perToken(rate: string): bigint {
  const [whole, fraction = ""] = rate.split(".");
  return BigInt(whole + fraction.padEnd(6, "0"));
}

export function estimateTokenPrice(
  card: RateCard,
  usage: Measurement,
  scope: "live" | "interrupted" | "final" = "final",
): TokenPrice {
  const snapshot = scope !== "final" && usage.coverage === "incomplete";
  if (!snapshot && usage.coverage !== "final_direct" && usage.coverage !== "settled_proxy")
    return unavailable("A complete, settled usage report is required.");
  const sources = card.sources.filter(
    (item) => item.provider === usage.provider && item.tariff === usage.tariff,
  );
  const source = sources[0];
  if (!source || sources.length !== 1)
    return unavailable("No unique rate for this provider and tariff.");
  const { models, ...provenance } = source;
  const matches = models.filter((item) => item.model === usage.model);
  const rates = matches[0];
  if (!rates || matches.length !== 1) return unavailable("No unique rate for this model.");
  if (
    [rates.input, rates.cacheRead, rates.cacheWrite, rates.output].some(
      (rate) => rate !== null && (typeof rate !== "string" || !usdRate.test(rate)),
    )
  )
    return unavailable("Invalid token rate.");

  const {
    input_tokens: input,
    output_tokens: output,
    cache_read_tokens: reads,
    cache_write_tokens: writes,
    reasoning_tokens: reasoning,
  } = usage;
  if (!snapshot && (input === null || output === null))
    return unavailable("Input or output tokens are missing.");
  if (
    [input, output, reads, writes, reasoning].some(
      (n) => n !== null && (!Number.isSafeInteger(n) || n < 0),
    ) ||
    (input !== null && (reads ?? 0) + (writes ?? 0) > input) ||
    (output !== null && (reasoning ?? 0) > output)
  )
    return unavailable("Inconsistent token counts.");

  const remainder = input === null ? null : input - (reads ?? 0) - (writes ?? 0);
  const sameAsInput = (rate: string | null) =>
    rate !== null && perToken(rates.input) === perToken(rate);
  const gaps: string[] = [];
  if (remainder && reads === null && !sameAsInput(rates.cacheRead))
    gaps.push("Cache read tokens are missing.");
  if (remainder && writes === null && !sameAsInput(rates.cacheWrite))
    gaps.push("Cache write tokens are missing.");
  // An unknown split makes only the remaining input ambiguous, not measured subsets.
  const pricedInput = gaps.length ? null : remainder;

  const lines: Line[] = [];
  // Snapshots can report subsets first. Once the total arrives, it
  // includes those tokens; never add reasoning to output or caches to input.
  for (const [category, tokens, rate] of [
    [
      reads === null || writes === null ? "Other input" : "Ordinary input",
      pricedInput,
      rates.input,
    ],
    ["Cache read", reads, rates.cacheRead],
    ["Cache write", writes, rates.cacheWrite],
    [output === null ? "Reasoning" : "Output", output ?? reasoning, rates.output],
  ] as const) {
    if (tokens === null) continue;
    if (rate === null && tokens > 0) {
      gaps.push(category + " rate is missing.");
      continue;
    }
    const picoUsd = rate === null ? 0n : BigInt(tokens) * perToken(rate);
    lines.push({ category, tokens, rate, picoUsd });
  }
  const partial = snapshot && scope === "interrupted";
  if (gaps.length && (!partial || !lines.some((line) => line.tokens > 0)))
    return unavailable(gaps.join(" "));
  if (partial && !lines.length)
    return unavailable("No token counts were reported before the run stopped.");
  if (partial) gaps.push("Only priced tokens reported before the run stopped are included.");
  return {
    kind: "estimated",
    ...(partial ? { partialReason: gaps.join(" ") } : {}),
    revision: card.revision,
    source: provenance,
    lines,
    picoUsd: lines.reduce((sum, line) => sum + line.picoUsd, 0n),
  };
}

export function dollars(picoUsd: bigint, precision: "compact" | "exact" = "compact"): string {
  const exact = precision === "exact";
  if (!exact && picoUsd > 0n && picoUsd < 100_000_000n) return "<$0.0001";
  const places = exact ? 12 : 4;
  const rounded = exact ? picoUsd : (picoUsd + 50_000_000n) / 100_000_000n;
  const digits = rounded.toString().padStart(places + 1, "0");
  const cents = digits.slice(-places).replace(/0+$/, "").padEnd(2, "0");
  return "$" + digits.slice(0, -places) + "." + cents;
}
