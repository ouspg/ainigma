import { createClient } from "@supabase/supabase-js";
import { withFetchTimeout } from "../lib/http/fetch-timeout";
import { getSupabasePublicConfig } from "../lib/supabase/config";
import type { Database } from "../lib/supabase/database.types";
import { isLocalAuthPersona } from "./dev-local-auth";
import { localAuthPersonaRecords, type LocalAuthPersonaRecord } from "./dev-local-auth.generated";

const fetchLocalSupabase = withFetchTimeout(globalThis.fetch, 10_000);

export function getLocalAuthPersona(value: string | null): LocalAuthPersonaRecord | null {
  return isLocalAuthPersona(value) ? localAuthPersonaRecords[value] : null;
}

export function createLocalSupabaseAdmin() {
  const { url } = getSupabasePublicConfig();
  const secretKey =
    import.meta.env.SUPABASE_SECRET_KEY ?? import.meta.env.SUPABASE_SERVICE_ROLE_KEY;

  if (!secretKey) {
    throw new Error(
      "Local auth requires SUPABASE_SECRET_KEY or SUPABASE_SERVICE_ROLE_KEY in the server environment.",
    );
  }

  return createClient<Database>(url, secretKey, {
    global: { fetch: fetchLocalSupabase },
    auth: {
      autoRefreshToken: false,
      detectSessionInUrl: false,
      persistSession: false,
    },
  });
}
