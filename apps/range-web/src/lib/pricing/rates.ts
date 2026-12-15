export const sourceUrls = {
  chatgpt: "https://developers.openai.com/api/docs/pricing.md",
  openrouter: "https://openrouter.ai/api/v1/models",
} as const;

// Exact decimal USD per million tokens, including base input on a cache write.
export const usdRate = /^(?:0|[1-9]\d{0,8})(?:\.\d{1,6})?$/;

export type ModelRates = {
  model: string;
  input: string;
  cacheRead: string;
  cacheWrite: string | null;
  output: string;
};

export type RateSource = {
  provider: string;
  url: string;
  retrievedAt: string;
  digest: string;
  tariff: string;
  models: readonly ModelRates[];
};

export type RateCard = { revision: string; sources: readonly RateSource[] };
