import type { APIRoute } from "astro";
import { safeNextPath } from "../../lib/auth/redirects";
import { routes } from "../../lib/routes";
import { createServerSupabaseClient } from "../../lib/supabase/server";

export const prerender = false;

export const GET: APIRoute = async (context) => {
  const { redirect, request } = context;
  const requestUrl = new URL(request.url);
  const code = requestUrl.searchParams.get("code");
  const tokenHash = requestUrl.searchParams.get("token_hash");
  const tokenType = requestUrl.searchParams.get("type");
  const next = safeNextPath(requestUrl.searchParams.get("next"));

  if (code) {
    const supabase = createServerSupabaseClient(context);
    const { error } = await supabase.auth.exchangeCodeForSession(code);
    if (!error) return redirect(next);
  } else if (tokenHash && tokenType === "magiclink") {
    const supabase = createServerSupabaseClient(context);
    const { error } = await supabase.auth.verifyOtp({ token_hash: tokenHash, type: "magiclink" });
    if (!error) return redirect(next);
  }

  const login = new URL(routes.login.path(), requestUrl.origin);
  login.searchParams.set("error", "auth_callback");
  login.searchParams.set("next", next);
  return redirect(`${login.pathname}${login.search}`);
};
