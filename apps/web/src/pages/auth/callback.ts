import type { APIRoute } from "astro";
import { authFailureFromSupabaseError, oauthRedirectErrorFromQuery } from "../../lib/auth/errors";
import { redirectAuthFailure, safeNextPath } from "../../lib/auth/redirects";
import { getLocale } from "../../lib/i18n";
import { getServerSupabaseClient } from "../../lib/supabase/server";

export const prerender = false;

export const GET: APIRoute = async (context) => {
  const { redirect, request } = context;
  const requestUrl = new URL(request.url);
  const code = requestUrl.searchParams.get("code");
  const tokenHash = requestUrl.searchParams.get("token_hash");
  const tokenType = requestUrl.searchParams.get("type");
  const next = safeNextPath(requestUrl.searchParams.get("next"));
  const locale = getLocale(requestUrl.searchParams.get("locale") ?? next.split("/")[1]);
  const upstreamError = oauthRedirectErrorFromQuery(requestUrl.searchParams);
  if (upstreamError) return redirectAuthFailure(context, upstreamError, next, locale);

  if (code) {
    const supabase = getServerSupabaseClient(context);
    const { error } = await supabase.auth.exchangeCodeForSession(code);
    if (!error) return redirect(next);
    return redirectAuthFailure(context, authFailureFromSupabaseError(error), next, locale);
  } else if (tokenHash && tokenType === "magiclink") {
    const supabase = getServerSupabaseClient(context);
    const { error } = await supabase.auth.verifyOtp({ token_hash: tokenHash, type: "magiclink" });
    if (!error) return redirect(next);
    return redirectAuthFailure(context, authFailureFromSupabaseError(error), next, locale);
  }

  return redirectAuthFailure(context, { kind: "missingCallbackCredential" }, next, locale);
};
