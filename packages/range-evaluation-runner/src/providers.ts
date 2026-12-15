import type { components } from "@ainigma/range-client";
import type { z } from "zod";
import { listModels, PlanLimit, SignInRequired } from "./chatgpt.ts";
import { PlanDisabled } from "./chatgpt-oauth.ts";
import { accessToken } from "./chatgpt-profile.ts";
import { harnessNames, type ModelProvider } from "./model.ts";
import { codexExecutable } from "./codex.ts";
import { chatgpt } from "./plan.ts";

type Catalog = components["schemas"]["Catalog"];
type Discovery = Pick<components["schemas"]["CatalogProvider"], "models" | "status">;

type Provider = {
  name: string;
  harnesses: readonly string[];
  discover(signal: AbortSignal): Promise<Discovery>;
  direct: (model: string, schema: z.ZodType) => Pick<ModelProvider, "infer">;
};

// Only code installed on the host can register a provider. Neither the catalog
// file nor a chat request can supply an endpoint or a credential.
const providers: Readonly<Record<string, Provider>> = {
  chatgpt: {
    name: "ChatGPT subscription",
    harnesses: Object.keys(harnessNames),
    direct: chatgpt,
    async discover(signal) {
      let authorized = false;
      try {
        const token = await accessToken(signal);
        authorized = true;
        return { status: "discovered", models: await listModels(token, signal) };
      } catch (error) {
        let status: Discovery["status"] = "unavailable";
        if (error instanceof PlanDisabled) status = "consent_required";
        else if (error instanceof PlanLimit) status = "limited";
        else if (!authorized && error instanceof SignInRequired) status = "sign_in_required";
        return { status, models: [] };
      }
    },
  },
};

export async function discover(signal: AbortSignal): Promise<Catalog> {
  const entries = Object.entries(providers);
  const discovered: Catalog["providers"] = [];
  for (const [id, provider] of entries) {
    const { status, models } = await provider.discover(signal);
    discovered.push({ id, name: provider.name, status, models });
  }
  const codexAvailable = !!(await codexExecutable(signal));
  const catalog: Catalog = {
    observed_at: new Date().toISOString(),
    providers: discovered,
    harnesses: Object.entries(harnessNames).map(([id, name]) => ({
      id,
      name,
      available: id !== "codex" || codexAvailable,
      provider_ids: entries.filter(([, entry]) => entry.harnesses.includes(id)).map(([key]) => key),
    })),
  };
  // Keep connection management available if the combined snapshot is too
  // large. Omit whole lists, preserving the order of the rest.
  for (const entry of discovered.toSorted((a, b) => b.models.length - a.models.length)) {
    if (Buffer.byteLength(JSON.stringify(catalog)) < 128 * 1024) break;
    entry.status = "unavailable";
    entry.models = [];
  }
  return catalog;
}

export function select(catalog: Catalog | undefined, provider: string, model: string) {
  const entry = catalog?.providers.find((item) => item.id === provider);
  if (entry?.status !== "discovered" || !entry.models.some((item) => item.id === model))
    return undefined;
  if (!Object.hasOwn(providers, provider)) return undefined;
  const registration = providers[provider];
  if (!registration) return undefined;
  return (schema: z.ZodType) => registration.direct(model, schema);
}
