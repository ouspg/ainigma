import assert from "node:assert/strict";
import { createHash, randomUUID } from "node:crypto";
import { existsSync, readFileSync, renameSync, rmSync, writeFileSync } from "node:fs";
import { parseArgs } from "node:util";
import { sourceUrls, usdRate, type RateCard, type RateSource } from "../src/lib/pricing/rates.ts";
import { isRecord, providers } from "./pricing-providers.ts";

const digest = (data: string | Buffer) => createHash("sha256").update(data).digest("hex");
const revision = (sources: RateCard["sources"]) => digest(JSON.stringify({ sources }));
const serialize = (card: RateCard) => JSON.stringify(card, null, 2) + "\n";

export function readCard(file: URL): RateCard {
  const text = readFileSync(file, "utf8");
  const card: unknown = JSON.parse(text);
  assert(isRecord(card) && Array.isArray(card["sources"]), "Invalid rate card");
  const sources = card["sources"];
  // An older approved card may predate a provider, tariff or model change.
  // Only the newly generated card must match the current adapters.
  for (const source of sources as unknown[]) {
    assert(
      isRecord(source) &&
        typeof source["provider"] === "string" &&
        typeof source["url"] === "string" &&
        typeof source["tariff"] === "string" &&
        typeof source["digest"] === "string" &&
        /^[a-f0-9]{64}$/.test(source["digest"]) &&
        typeof source["retrievedAt"] === "string" &&
        new Date(source["retrievedAt"]).toISOString() === source["retrievedAt"] &&
        Array.isArray(source["models"]),
      "Unexpected rate source",
    );
    for (const row of source["models"] as unknown[]) {
      assert(isRecord(row) && typeof row["model"] === "string", "Invalid model rate");
      for (const key of ["input", "output", "cacheRead", "cacheWrite"]) {
        const price: unknown = row[key];
        assert(
          (key === "cacheWrite" && price === null) ||
            (typeof price === "string" && usdRate.test(price)),
          `Invalid ${key} price for ${row["model"]}`,
        );
      }
    }
  }
  const normalized = { revision: revision(sources), sources };
  assert(
    serialize(normalized) === text,
    "Rate card drift detected. Review local edits before refreshing.",
  );
  return normalized;
}

async function retrieve(adapter: (typeof providers)[number]): Promise<RateSource> {
  const { provider, tariff } = adapter;
  const url = sourceUrls[provider];
  const response = await fetch(url, { signal: AbortSignal.timeout(15_000), redirect: "error" });
  if (response.status !== 200 || !response.body) {
    await response.body?.cancel();
    throw new Error(`${provider} pricing returned HTTP ${response.status}`);
  }
  const chunks: Uint8Array[] = [];
  let bytes = 0;
  for await (const chunk of response.body) {
    bytes += chunk.byteLength;
    assert(bytes <= 4 * 1024 * 1024, `Oversized ${provider} response`);
    chunks.push(chunk);
  }
  const data = Buffer.concat(chunks);
  const models = adapter.parse(new TextDecoder("utf-8", { fatal: true }).decode(data));
  return {
    provider,
    url,
    retrievedAt: new Date().toISOString(),
    digest: digest(data),
    tariff,
    models,
  };
}

export async function refresh(file: URL, approval?: string) {
  const fetched: RateSource[] = [];
  for (const adapter of providers) fetched.push(await retrieve(adapter));
  const previous = existsSync(file) ? readCard(file) : undefined;
  const sources = fetched.map((source) => {
    const old = previous?.sources.find(
      (item) =>
        item.provider === source.provider &&
        item.url === source.url &&
        item.tariff === source.tariff,
    );
    return old && JSON.stringify(old.models) === JSON.stringify(source.models) ? old : source;
  });
  const card: RateCard = { revision: revision(sources), sources };
  if (card.revision === previous?.revision) return;

  // Bind approval to the existing revision and proposed rates. Retrieval metadata changes on every fetch.
  const rates = sources.map(({ provider, url, tariff, models }) => ({
    provider,
    url,
    tariff,
    models,
  }));
  const required = digest(JSON.stringify({ previous: previous?.revision, rates }));
  if (approval === undefined) return { card, required };
  assert(approval === required, "Pricing changed or approval does not match. Review again.");
  const temp = new URL(`./rate-card-${randomUUID()}.tmp`, file);
  try {
    writeFileSync(temp, serialize(card), { flag: "wx", flush: true });
    renameSync(temp, file);
  } finally {
    rmSync(temp, { force: true });
  }
  return;
}

if (import.meta.main) {
  const file = new URL("../src/lib/pricing/rate-card.json", import.meta.url);
  const { values } = parseArgs({ options: { approve: { type: "string" } } });
  try {
    const proposal = await refresh(file, values.approve);
    if (proposal) {
      console.log(serialize(proposal.card));
      console.log("Review the USD rates per million tokens before applying them.");
      console.log(
        `vp run --filter @ainigma/range-operator pricing:refresh --approve ${proposal.required}`,
      );
    } else {
      console.log(`Active pricing revision ${readCard(file).revision}`);
    }
  } catch (error) {
    console.error("Refresh failed. Existing rates may be stale.", error);
    process.exitCode = 1;
  }
}
