import { z } from "zod";

import { offeringRouteKeySchema, type AllowlistEntryResult } from "./contracts.ts";

const maximumImportEntries = 10_000;
const githubExternalUserIdSchema = z
  .string()
  .trim()
  .min(1)
  .max(32)
  .regex(/^[1-9][0-9]*$/, "GitHub external_user_id must be a positive integer string.");
const githubImportSchema = z
  .array(z.object({ external_user_id: githubExternalUserIdSchema }))
  .max(maximumImportEntries);

export const allowlistImportProviderSchema = z.enum(["github"]);
export type AllowlistImportProvider = z.infer<typeof allowlistImportProviderSchema>;

export type AllowlistImportEntry = Readonly<{
  readonly identifierKind: "external_user_id";
  readonly identifierValue: string;
}>;

export type AllowlistImportAdapter = Readonly<{
  readonly provider: AllowlistImportProvider;
  readonly parse: (input: unknown) => readonly AllowlistImportEntry[];
}>;

export type AllowlistImportSummary = Readonly<{
  readonly provider: AllowlistImportProvider;
  readonly processed_identifier_count: number;
  readonly auto_approved_request_count: number;
  readonly skipped_request_count: number;
}>;

export type ExternalUserIdAllowlistWriter = Readonly<{
  readonly addAllowlistEntry: (
    offeringRouteKey: string,
    identifierKind: "external_user_id",
    identifierValue: string,
  ) => Promise<AllowlistEntryResult>;
}>;

function formatValidationError(provider: AllowlistImportProvider, error: z.ZodError): Error {
  const issues = error.issues
    .map((issue) => {
      const location = issue.path.length === 0 ? "input" : issue.path.join(".");
      return `${location}: ${issue.message}`;
    })
    .join("; ");
  return new Error(`Invalid ${provider} allowlist import: ${issues}`);
}

export const githubAllowlistImportAdapter: AllowlistImportAdapter = {
  provider: "github",
  parse(input) {
    const parsed = githubImportSchema.safeParse(input);
    if (!parsed.success) throw formatValidationError("github", parsed.error);

    const identifiers = new Set(parsed.data.map((entry) => entry.external_user_id));
    return Array.from(identifiers, (identifierValue) => ({
      identifierKind: "external_user_id" as const,
      identifierValue,
    }));
  },
};

const adapters: Readonly<Record<AllowlistImportProvider, AllowlistImportAdapter>> = {
  github: githubAllowlistImportAdapter,
};

export function allowlistImportAdapter(provider: AllowlistImportProvider): AllowlistImportAdapter {
  return adapters[allowlistImportProviderSchema.parse(provider)];
}

function parseJson(source: string): unknown {
  try {
    return JSON.parse(source) as unknown;
  } catch (error: unknown) {
    throw new Error("Allowlist import file is not valid JSON.", { cause: error });
  }
}

export async function importAllowlistJson(
  operations: ExternalUserIdAllowlistWriter,
  offeringRouteKey: string,
  adapter: AllowlistImportAdapter,
  source: string,
): Promise<AllowlistImportSummary> {
  const validatedOfferingRouteKey = offeringRouteKeySchema.parse(offeringRouteKey);
  const entries = adapter.parse(parseJson(source));
  let autoApprovedRequestCount = 0;
  let skippedRequestCount = 0;

  for (const entry of entries) {
    const result = await operations.addAllowlistEntry(
      validatedOfferingRouteKey,
      entry.identifierKind,
      entry.identifierValue,
    );
    autoApprovedRequestCount += result.auto_approved_request_count;
    skippedRequestCount += result.skipped_request_count;
  }

  return {
    provider: adapter.provider,
    processed_identifier_count: entries.length,
    auto_approved_request_count: autoApprovedRequestCount,
    skipped_request_count: skippedRequestCount,
  };
}
