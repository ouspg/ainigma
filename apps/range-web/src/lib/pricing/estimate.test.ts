import { assert, describe, expect, it } from "vite-plus/test";
import { priceCaption } from "../scoreboard-price.ts";
import { createSampleReleases } from "../scoreboard-samples.ts";
import { scoreboardGroups } from "../scoreboard.ts";
import { dollars, estimateTokenPrice, priceSummary } from "./estimate.ts";
import rateCard from "./rate-card.json";
import type { ModelRates, RateCard } from "./rates.ts";

const rates = {
  model: "example",
  input: "2.00",
  cacheRead: "0.20",
  cacheWrite: "2.50",
  output: "8.00",
};
const source = {
  provider: "direct",
  tariff: "short-30m",
  url: "https://example.com/prices",
  retrievedAt: "2026-01-01T00:00:00.000Z",
  digest: "a".repeat(64),
};
const routedSource = { ...source, provider: "router", tariff: "standard" };
const revision = "b".repeat(64);
const direct = { ...source, models: [rates] };
const card = {
  revision,
  sources: [direct, { ...routedSource, models: [rates] }],
} satisfies RateCard;
const usage = {
  provider: source.provider,
  tariff: source.tariff,
  model: rates.model,
  coverage: "final_direct",
  input_tokens: 2_000,
  cache_read_tokens: 500,
  cache_write_tokens: 100,
  output_tokens: 400,
  reasoning_tokens: 100,
} as const;
const zero = {
  input_tokens: 0,
  cache_read_tokens: 0,
  cache_write_tokens: 0,
  output_tokens: 0,
  reasoning_tokens: 0,
};

function cardWith(change: Partial<ModelRates>): RateCard {
  return { revision, sources: [{ ...source, models: [{ ...rates, ...change }] }] };
}

describe("token price estimates", () => {
  it.each([
    ["final_direct", source],
    ["settled_proxy", routedSource],
  ] as const)("reproduces the §8.5 example from %s usage", (coverage, provenance) => {
    const report = { ...usage, ...provenance, coverage, cost: "$100.00" };
    const price = estimateTokenPrice(card, report);
    expect(price).toEqual({
      kind: "estimated",
      revision,
      source: provenance,
      lines: [
        { category: "Ordinary input", tokens: 1_400, rate: "2.00", picoUsd: 2_800_000_000n },
        { category: "Cache read", tokens: 500, rate: "0.20", picoUsd: 100_000_000n },
        { category: "Cache write", tokens: 100, rate: "2.50", picoUsd: 250_000_000n },
        { category: "Output", tokens: 400, rate: "8.00", picoUsd: 3_200_000_000n },
      ],
      picoUsd: 6_350_000_000n,
    });
    assert(price.kind === "estimated");
    expect(dollars(price.picoUsd, "exact")).toBe("$0.00635");
  });

  it.each([
    [1, 3n, "$0.000000000003", "<$0.0001"],
    [Number.MAX_SAFE_INTEGER, 27_021_597_764_222_973n, "$27021.597764222973", "$27021.5978"],
  ] as const)("keeps prices exact for %s tokens", (input_tokens, picoUsd, exact, compact) => {
    const price = estimateTokenPrice(cardWith({ input: "0.000003" }), {
      ...usage,
      ...zero,
      input_tokens,
    });
    expect(price).toMatchObject({ kind: "estimated", picoUsd });
    assert(price.kind === "estimated");
    expect(dollars(price.picoUsd, "exact")).toBe(exact);
    expect(dollars(price.picoUsd)).toBe(compact);
  });

  it("prices measured zero with an absent cache-write rate", () => {
    const price = estimateTokenPrice(cardWith({ cacheWrite: null }), { ...usage, ...zero });
    expect(price).toMatchObject({ kind: "estimated", picoUsd: 0n });
    expect(priceCaption(priceSummary([price]))).toBe("Total price $0.00");
  });

  it("prices cache reads with a zero rate", () => {
    expect(estimateTokenPrice(cardWith({ cacheRead: "0" }), usage)).toMatchObject({
      kind: "estimated",
      picoUsd: 6_250_000_000n,
    });
  });

  it("prices a combined input count when the rates are equal in value", () => {
    const price = estimateTokenPrice(cardWith({ cacheRead: "2", cacheWrite: "2.0" }), {
      ...usage,
      cache_read_tokens: null,
      cache_write_tokens: null,
    });
    expect(price).toMatchObject({ kind: "estimated", picoUsd: 7_200_000_000n });
  });

  it.each([
    ["incomplete coverage", { coverage: "incomplete" }, /complete/i],
    ["another provider", { provider: "elsewhere" }, /provider/i],
    ["an unresolved tariff", { tariff: "short-12h" }, /tariff/i],
    ["an unmatched model", { model: "example:batch" }, /model/i],
    ["missing input", { input_tokens: null }, /input/i],
    ["missing output", { output_tokens: null }, /output/i],
    ["missing cache reads", { cache_read_tokens: null }, /cache read/i],
    ["missing cache writes", { cache_write_tokens: null }, /cache write/i],
    ["cache counts exceeding input", { input_tokens: 599 }, /token counts/i],
    ["reasoning exceeding output", { reasoning_tokens: 401 }, /token counts/i],
    ["an unsafe token count", { input_tokens: Number.MAX_SAFE_INTEGER + 1 }, /token counts/i],
  ] as const)("explains why %s is unavailable", (_description, change, reason) => {
    expect(estimateTokenPrice(card, { ...usage, ...change })).toMatchObject({
      kind: "unavailable",
      reason: expect.stringMatching(reason),
    });
  });

  it.each([
    ["ambiguous tariffs", [direct, direct], /tariff/i],
    ["ambiguous model rates", [{ ...direct, models: [rates, rates] }], /model/i],
    [
      "missing rate for nonzero cache writes",
      cardWith({ cacheWrite: null }).sources,
      /cache write/i,
    ],
    ["malformed rate", cardWith({ output: "-8" }).sources, /rate/i],
  ] as const)("rejects %s", (_description, sources, reason) => {
    expect(estimateTokenPrice({ revision, sources }, usage)).toMatchObject({
      kind: "unavailable",
      reason: expect.stringMatching(reason),
    });
  });
});

describe("scoreboard price captions", () => {
  const priced = estimateTokenPrice(card, usage);
  const gap = estimateTokenPrice(card, { ...usage, coverage: "incomplete" });
  const differentRevision = estimateTokenPrice({ ...card, revision: "c".repeat(64) }, usage);

  it.each([
    ["an empty selection", [], ""],
    ["no estimates", [gap], "Total price unavailable"],
    ["estimates for every run", [priced, priced], "Total price $0.0127"],
    ["a partial estimate", [priced, gap], "Subtotal $0.0064 · 1 of 2 runs priced"],
    [
      "mixed revisions",
      [priced, differentRevision, gap],
      "Total unavailable across different rate cards.",
    ],
  ] as const)("reports %s", (_description, prices, caption) => {
    expect(priceCaption(priceSummary(prices))).toBe(caption);
  });

  it("shows a subtotal for sample standings with a gap in final usage", () => {
    const [release] = createSampleReleases();
    assert(release);
    const runs = scoreboardGroups(release, {
      assisted: false,
      result: "final",
      taskId: "",
    }).flatMap((group) => group.runs);
    const pricedRuns = runs.filter((run) => run.price.kind === "estimated");
    expect(pricedRuns.length).toBeGreaterThan(0);
    expect(pricedRuns.length).toBeLessThan(runs.length);
    expect(pricedRuns.some((run) => run.status === "expired")).toBe(true);
    expect(
      pricedRuns.every(
        (run) => run.price.kind === "estimated" && run.price.revision === rateCard.revision,
      ),
    ).toBe(true);
    expect(priceCaption(priceSummary(runs.map((run) => run.price)))).toMatch(
      new RegExp(`^Subtotal \\$.* · ${pricedRuns.length} of ${runs.length} runs priced$`),
    );
  });
});
