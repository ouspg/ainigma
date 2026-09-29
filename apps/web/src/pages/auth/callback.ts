import type { APIRoute } from "astro";
import { authFailureFromSupabaseError, oauthRedirectErrorFromQuery } from "../../lib/auth/errors";
import { authFailureRedirectPath, safeNextPath } from "../../lib/auth/redirects";
import { createServerSupabaseClient } from "../../lib/supabase/server";

export const prerender = false;

export const GET: APIRoute = async (context) => {
  const { redirect, request } = context;
  const requestUrl = new URL(request.url);
  const code = requestUrl.searchParams.get("code");
  const tokenHash = requestUrl.searchParams.get("token_hash");
  const tokenType = requestUrl.searchParams.get("type");
  const next = safeNextPath(requestUrl.searchParams.get("next"));
  const upstreamError = oauthRedirectErrorFromQuery(requestUrl.searchParams);
  if (upstreamError) return redirect(authFailureRedirectPath(upstreamError, next));

  if (code) {
    const supabase = createServerSupabaseClient(context);
    const { error } = await supabase.auth.exchangeCodeForSession(code);
    if (!error) return redirect(next);
    return redirect(authFailureRedirectPath(authFailureFromSupabaseError(error), next));
  } else if (tokenHash && tokenType === "magiclink") {
    const supabase = createServerSupabaseClient(context);
    const { error } = await supabase.auth.verifyOtp({ token_hash: tokenHash, type: "magiclink" });
    if (!error) return redirect(next);
    return redirect(authFailureRedirectPath(authFailureFromSupabaseError(error), next));
  }

  return redirect(authFailureRedirectPath({ kind: "missingCallbackCredential" }, next));
};
