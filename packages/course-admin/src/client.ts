import { createClient, type SupabaseClient } from "@supabase/supabase-js";
import type { Database } from "@ainigma/supabase-types/public";

export type SupabaseClientConfig = Readonly<{
  readonly url: string;
  readonly publishableKey: string;
  readonly accessToken: string;
}>;

const requestTimeoutMilliseconds = 10_000;

const fetchWithTimeout: typeof fetch = (input, init) => {
  const timeoutSignal = AbortSignal.timeout(requestTimeoutMilliseconds);
  const signal =
    init?.signal == null ? timeoutSignal : AbortSignal.any([init.signal, timeoutSignal]);
  return fetch(input, { ...init, signal });
};

function requiredValue(name: string, value: string | undefined): string {
  if (value === undefined || value.trim() === "") {
    throw new Error(`Missing ${name}.`);
  }
  return value;
}

/**
 * Create a client for a user session. The access token is forwarded as the
 * caller's bearer token; no service-role credential is accepted here.
 */
export function createAuthenticatedSupabaseClient(
  config: SupabaseClientConfig,
): SupabaseClient<Database> {
  return createClient<Database>(
    requiredValue("Supabase URL", config.url),
    requiredValue("Supabase publishable key", config.publishableKey),
    {
      auth: {
        persistSession: false,
        autoRefreshToken: false,
        detectSessionInUrl: false,
      },
      global: {
        fetch: fetchWithTimeout,
        headers: {
          Authorization: `Bearer ${requiredValue("Supabase access token", config.accessToken)}`,
        },
      },
    },
  );
}

export function createAuthenticatedSupabaseClientFromEnvironment(
  environment: Readonly<Record<string, string | undefined>>,
): SupabaseClient<Database> {
  return createAuthenticatedSupabaseClient({
    url: requiredValue("SUPABASE_URL", environment["SUPABASE_URL"]),
    publishableKey: requiredValue(
      "SUPABASE_PUBLISHABLE_KEY",
      environment["SUPABASE_PUBLISHABLE_KEY"],
    ),
    accessToken: requiredValue("SUPABASE_ACCESS_TOKEN", environment["SUPABASE_ACCESS_TOKEN"]),
  });
}
