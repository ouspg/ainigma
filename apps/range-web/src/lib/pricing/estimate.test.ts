import { assert, describe, expect, it } from "vite-plus/test";
import { dollars, estimateTokenPrice } from "./estimate.ts";
import type { ModelRates, RateCard } from "./rates.ts";
import { priceLabel, reportPrice, totalTrialCost } from "./report.ts";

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

function cardWith(change: Partial<ModelRates>) {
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

  it("prices discounted cache reads when unreported cache writes cost the base input rate", () => {
    const price = estimateTokenPrice(
      cardWith({ input: "0.15", cacheRead: "0.003", cacheWrite: "0.15", output: "0.6" }),
      {
        ...usage,
        input_tokens: 1_145_109,
        cache_read_tokens: 301_312,
        cache_write_tokens: null,
        output_tokens: 45_170,
      },
    );
    expect(price).toMatchObject({ kind: "estimated", picoUsd: 154_575_486_000n });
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

describe("evaluation cost totals", () => {
  const completed = { run_id: "first", status: "completed", pricing: { card, ...usage } } as const;
  const pending = {
    ...completed.pricing,
    coverage: "incomplete",
    input_tokens: null,
    output_tokens: null,
    cache_read_tokens: null,
    cache_write_tokens: null,
    reasoning_tokens: null,
  } as const;
  const queued = { run_id: null, status: "queued", pricing: pending } as const;
  const running = { run_id: "second", status: "running", pricing: pending } as const;
  const live = { ...completed.pricing, coverage: "incomplete" } as const;

  it("starts priced trials at zero without reporting measured tokens", () => {
    expect(totalTrialCost([queued])).toBe("$0.00");
    expect(totalTrialCost([running])).toBe("$0.00");
    expect(reportPrice(running)).toMatchObject({ kind: "estimated", picoUsd: 0n, lines: [] });
    expect(totalTrialCost([completed, queued, running])).toBe("$0.0064");
  });

  it("uses the latest cumulative sample once and rounds only after summing repetitions", () => {
    const first = { ...running, pricing: { ...live, ...zero, input_tokens: 1_000 } };
    const next = { ...running, pricing: live };
    expect(totalTrialCost([completed, first])).toBe("$0.0084");
    expect(totalTrialCost([completed, next])).toBe("$0.0127");
    expect(totalTrialCost([completed, { ...completed, run_id: "second" }])).toBe("$0.0127");
  });

  it("prices available live categories without double-counting subsets", () => {
    const partial = { ...pending, cache_read_tokens: 500, reasoning_tokens: 100 };
    expect(totalTrialCost([{ ...running, pricing: partial }])).toBe("$0.0009");
    expect(totalTrialCost([{ ...running, pricing: { ...partial, output_tokens: 400 } }])).toBe(
      "$0.0033",
    );
    expect(
      totalTrialCost([
        { ...running, pricing: { ...live, output_tokens: null, reasoning_tokens: null } },
      ]),
    ).toBe("$0.0032");
    expect(totalTrialCost([{ ...running, pricing: live }])).toBe("$0.0064");
  });

  it("keeps missing rates and invalid live evidence unavailable", () => {
    expect(totalTrialCost([{ ...queued, pricing: null }])).toBe("Unavailable");
    expect(totalTrialCost([{ ...running, pricing: null }])).toBe("Unavailable");
    expect(totalTrialCost([{ ...running, pricing: { ...pending, model: "unknown" } }])).toBe(
      "Unavailable",
    );
    expect(totalTrialCost([{ ...running, pricing: { ...live, input_tokens: 599 } }])).toBe(
      "Unavailable",
    );
    expect(totalTrialCost([{ ...running, pricing: { ...live, cache_read_tokens: null } }])).toBe(
      "Unavailable",
    );
  });

  it.each(["cancelled", "expired"] as const)(
    "preserves the last measured cost of a %s trial without changing another trial's price",
    (status) => {
      const stopped = { ...running, status, pricing: live };
      expect(priceLabel(reportPrice(stopped))).toBe("$0.0064 (partial)");
      expect(totalTrialCost([completed, stopped])).toBe("$0.0127 (partial)");
      expect(priceLabel(reportPrice(completed))).toBe("$0.0064");
      expect(totalTrialCost([{ ...stopped, pricing: pending }])).toBe("Unavailable");
      expect(totalTrialCost([{ ...stopped, pricing: { ...pending, ...zero } }])).toBe(
        "$0.00 (partial)",
      );
      expect(totalTrialCost([{ ...stopped, pricing: { ...pending, output_tokens: 400 } }])).toBe(
        "$0.0032 (partial)",
      );
    },
  );

  it("keeps independently priced categories when the input split is unknown at cancellation", () => {
    const stopped = { ...running, status: "cancelled", pricing: live } as const;
    const pricing = { ...live, cache_read_tokens: null };
    const price = reportPrice({ ...stopped, pricing });
    expect(price).toMatchObject({
      kind: "estimated",
      partialReason: expect.stringMatching(/cache read/i),
      picoUsd: 3_450_000_000n,
      lines: [{ category: "Cache write" }, { category: "Output" }],
    });
    expect(priceLabel(price)).toBe("$0.0035 (partial)");
    expect(
      totalTrialCost([{ ...stopped, pricing: { ...pricing, cache_write_tokens: null } }]),
    ).toBe("$0.0032 (partial)");
    expect(
      totalTrialCost([{ ...stopped, pricing: { ...live, card: cardWith({ cacheWrite: null }) } }]),
    ).toBe("$0.0061 (partial)");
  });

  it("does not report zero for unpriceable usage or accept inconsistent interrupted counts", () => {
    const stopped = { ...running, status: "expired" } as const;
    const ambiguous = { ...pending, input_tokens: 100, cache_write_tokens: 0 };
    expect(reportPrice({ ...stopped, pricing: ambiguous })).toMatchObject({
      kind: "unavailable",
      reason: expect.stringMatching(/cache read/i),
    });
    expect(totalTrialCost([{ ...stopped, pricing: { ...live, input_tokens: 599 } }])).toBe(
      "Unavailable",
    );
  });

  it("keeps completed reports strict and labels mixed coverage as a subtotal", () => {
    const incomplete = { ...running, status: "completed", pricing: live } as const;
    expect(totalTrialCost([incomplete])).toBe("Unavailable");
    expect(totalTrialCost([incomplete, completed])).toBe("$0.0064 (partial)");
    expect(totalTrialCost([completed, { ...running, pricing: null }])).toBe("$0.0064 (partial)");
  });

  it("excludes cancellations before start but not deleted runs", () => {
    const cancelled = { run_id: null, status: "cancelled" } as const;
    expect(totalTrialCost([completed, cancelled])).toBe("$0.0064");
    expect(totalTrialCost([completed, { ...cancelled, deleted: true }])).toBe("$0.0064 (partial)");
  });
});
