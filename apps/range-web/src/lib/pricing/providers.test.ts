import { createHash } from "node:crypto";
import { existsSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { pathToFileURL } from "node:url";
import { assert, describe, expect, it, vi } from "vite-plus/test";
import { openAI, openRouter, providers } from "../../../scripts/pricing-providers.ts";
import { readCard, refresh } from "../../../scripts/pricing.ts";
import { sourceUrls } from "./rates.ts";

const markdown = `Prices per 1M tokens.
Standard
### Standard pricing data

| Model | Short context input | Short context output | Short context cached input | Short context 30m write | Short context 12h write |
| --- | --- | --- | --- | --- | --- |
| gpt-6.3-astra | $8.00 | $40.00 | $0.40 | $10.00 | $20.00 |
| gpt-6.2-sol | $2.00 | $10.00 | $0.10 | $2.50 | $5.00 |
| gpt-6.1-terra | $1.00 | $5.00 | $0.05 | $1.25 | $2.50 |
| gpt-6-luna | $0.10 | $0.50 | $0.01 | $0.125 | $0.25 |

### Fast pricing data
| gpt-6-luna | $0.20 | $1.00 | $0.02 | $0.25 | $0.50 |`;

const id = "openai/gpt-5.4-mini";
const pricing = { prompt: "0.00000075", completion: "0.0000045", input_cache_read: "0.000000075" };
const catalog = JSON.stringify({ data: [{ id: id + ":batch" }, { id, pricing }] });

describe("pricing providers", () => {
  it("uses only the standard short-context table and 30-minute writes", () => {
    expect(openAI.parse(markdown).at(-1)).toEqual({
      model: "gpt-6-luna",
      input: "0.1",
      output: "0.5",
      cacheRead: "0.01",
      cacheWrite: "0.125",
    });
  });

  it.each([
    ["1M", "1K"],
    ["30m", "24h"],
    ["---", "extra tariff"],
    ["$40", "€40"],
    ["gpt-6.2-sol", "gpt-6.3-astra"],
    ["$0.125", "-"],
  ])("rejects changes from %s to %s", (from, to) => {
    expect(() => openAI.parse(markdown.replace(from, to))).toThrow();
  });

  it("converts OpenRouter USD per token exactly and keeps unsupported writes unknown", () => {
    expect(openRouter.parse(catalog)).toEqual([
      { model: id, input: "0.75", output: "4.5", cacheRead: "0.075", cacheWrite: null },
    ]);
  });

  it.each([
    { prompt: 0.00000075 },
    { completion: "-1" },
    { input_cache_read: "0.0000000000001" },
    { overrides: [{ min_prompt_tokens: 200000 }] },
    { currency: "EUR" },
  ])("rejects unsupported OpenRouter pricing %j", (change) => {
    const body = JSON.stringify({ data: [{ id, pricing: { ...pricing, ...change } }] });
    expect(() => openRouter.parse(body)).toThrow();
  });
});

it("checks the committed card schema and revision offline", () => {
  const { revision, sources } = readCard(new URL("./rate-card.json", import.meta.url));
  expect(revision).toBe(createHash("sha256").update(JSON.stringify({ sources })).digest("hex"));
  expect(
    sources.map(({ provider, url, tariff, models }) => ({
      provider,
      url,
      tariff,
      models: models.map((row) => row.model),
    })),
  ).toEqual(
    providers.map(({ provider, tariff, models }) => ({
      provider,
      url: sourceUrls[provider],
      tariff,
      models,
    })),
  );
});

it("upgrades an older card only after approval and preserves unchanged sources", async ({
  onTestFinished,
}) => {
  const directory = mkdtempSync(join(tmpdir(), "pricing-upgrade-"));
  const file = pathToFileURL(join(directory, "rate-card.json"));
  onTestFinished(() => {
    vi.unstubAllGlobals();
    rmSync(directory, { recursive: true, force: true });
  });
  vi.stubGlobal(
    "fetch",
    async (url: string) => new Response(url === sourceUrls.chatgpt ? markdown : catalog),
  );
  const current = await refresh(file);
  assert(current);
  const [ai, router] = current.card.sources;
  assert(ai && router);
  const sources = [router, { ...ai, tariff: "retired", models: ai.models.slice(1) }];
  const revision = createHash("sha256").update(JSON.stringify({ sources })).digest("hex");
  writeFileSync(file, JSON.stringify({ revision, sources }, null, 2) + "\n");
  const upgrade = await refresh(file);
  assert(upgrade);
  expect(readCard(file).revision).toBe(revision);
  expect(upgrade.card.sources[1]).toEqual(router);
  await refresh(file, upgrade.required);
  expect(readCard(file).sources[0]).toMatchObject({ tariff: ai.tariff, models: ai.models });
});

it("requires review and preserves the approved card across refresh failures and retries", async ({
  onTestFinished,
}) => {
  const directory = mkdtempSync(join(tmpdir(), "pricing-"));
  const file = pathToFileURL(join(directory, "rate-card.json"));
  onTestFinished(() => {
    vi.unstubAllGlobals();
    rmSync(directory, { recursive: true, force: true });
  });
  let router = catalog;
  vi.stubGlobal("fetch", async (url: string, init: RequestInit) => {
    expect(init.redirect).toBe("error");
    expect(init.signal).toBeInstanceOf(AbortSignal);
    if (url === sourceUrls.chatgpt) return new Response(markdown);
    expect(url).toBe(sourceUrls.openrouter);
    return new Response(router);
  });
  const initial = await refresh(file);
  assert(initial);
  expect(existsSync(file)).toBe(false);
  await refresh(file, initial.required);
  const approved = readCard(file);
  router += "\n";
  expect(await refresh(file)).toBeUndefined();
  router = catalog.replace("0.00000075", "0.00000095");
  const changed = await refresh(file);
  assert(changed);
  expect(changed.card.sources[0]).toEqual(approved.sources[0]);
  await expect(refresh(file, initial.required)).rejects.toThrow("approval");
  router = "x".repeat(4 * 1024 * 1024 + 1);
  await expect(refresh(file, changed.required)).rejects.toThrow("Oversized");
  expect(readCard(file)).toEqual(approved);
  router = catalog;
  writeFileSync(file, readFileSync(file, "utf8").replace('"0.75"', '"0.76"'));
  await expect(refresh(file, changed.required)).rejects.toThrow("drift");
});
