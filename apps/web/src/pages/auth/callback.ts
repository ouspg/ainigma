import type { APIRoute } from "astro";
import { authFailureFromSupabaseError, oauthRedirectErrorFromQuery } from "../../lib/auth/errors";
import { redirectAuthFailure, safeNextPath } from "../../lib/auth/redirects";
import { getLocale } from "../../lib/i18n";
import { getServerSupabaseClient } from "../../lib/supabase/server";

export const GET: APIRoute = async (context) => {
  const { redirect, url } = context;
  const code = url.searchParams.get("code");
  const next = safeNextPath(url.searchParams.get("next"));
  const locale = getLocale(url.searchParams.get("locale") ?? next.split("/")[1]);
  const upstreamError = oauthRedirectErrorFromQuery(url.searchParams);
  if (upstreamError) return redirectAuthFailure(context, upstreamError, next, locale);

  if (code) {
    const supabase = getServerSupabaseClient(context);
    const { error } = await supabase.auth.exchangeCodeForSession(code);
    if (!error) return redirect(next);
    return redirectAuthFailure(context, authFailureFromSupabaseError(error), next, locale);
  }

  return redirectAuthFailure(context, { kind: "missingCallbackCredential" }, next, locale);
};
