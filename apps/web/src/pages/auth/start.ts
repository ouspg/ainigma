import type { APIContext, APIRoute } from "astro";
import { safeNextPath } from "../../lib/auth/redirects";
import { requireSameOriginRequest } from "../../lib/http/endpoint";
import { routes } from "../../lib/routes";
import { getSupabasePublicConfig } from "../../lib/supabase/config";
import { createServerSupabaseClient } from "../../lib/supabase/server";

export const prerender = false;

function loginErrorRedirect(
  redirect: APIContext["redirect"],
  requestUrl: URL,
  next: string,
): Response {
  const login = new URL(routes.login.path(), requestUrl.origin);
  login.searchParams.set("error", "auth_start");
  login.searchParams.set("next", next);
  return redirect(`${login.pathname}${login.search}`, 303);
}

export const POST: APIRoute = async (context) => {
  const { redirect, request } = context;
  const requestUrl = new URL(request.url);
  const originError = requireSameOriginRequest(request);
  if (originError) return originError;

  const formData = await request.formData();
  const submittedNext = formData.get("next");
  const next = safeNextPath(
    typeof submittedNext === "string" ? submittedNext : null,
  );
  const callbackUrl = new URL(routes.authCallback.path(), requestUrl.origin);
  callbackUrl.searchParams.set("next", next);

  const supabase = createServerSupabaseClient(context);
  const { data, error } = await supabase.auth.signInWithOAuth({
    provider: "github",
    options: {
      redirectTo: callbackUrl.toString(),
      // GitHub may hide the public email. This permits Supabase to receive a
      // provider-verified address when the user grants the read-only scope, alllowing enumerating GitHub API `/user/emails` endpoint. Not added yet - or maybe never.
      // scopes: "user:email",
    },
  });

  if (error || !data.url) {
    return loginErrorRedirect(redirect, requestUrl, next);
  }

  const authorizationUrl = new URL(data.url);
  const publicSupabaseUrl = new URL(getSupabasePublicConfig().url);
  authorizationUrl.protocol = publicSupabaseUrl.protocol;
  authorizationUrl.hostname = publicSupabaseUrl.hostname;
  authorizationUrl.port = publicSupabaseUrl.port;
  return redirect(authorizationUrl.toString(), 303);
};
