import type { APIRoute } from "astro";
import { authFailureFromSupabaseError } from "../../lib/auth/errors";
import { authFailureRedirectPath, safeNextPath } from "../../lib/auth/redirects";
import { requireSameOriginRequest } from "../../lib/http/endpoint";
import { routes } from "../../lib/routes";
import { getSupabasePublicConfig } from "../../lib/supabase/config";
import { createServerSupabaseClient } from "../../lib/supabase/server";

export const prerender = false;

export const POST: APIRoute = async (context) => {
  const { redirect, request } = context;
  const requestUrl = new URL(request.url);
  const originError = requireSameOriginRequest(request);
  if (originError) return originError;

  const formData = await request.formData();
  const submittedNext = formData.get("next");
  const next = safeNextPath(typeof submittedNext === "string" ? submittedNext : null);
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

  if (error) {
    return redirect(authFailureRedirectPath(authFailureFromSupabaseError(error), next), 303);
  }
  if (!data.url) {
    return redirect(authFailureRedirectPath({ kind: "missingAuthorizationUrl" }, next), 303);
  }

  const authorizationUrl = new URL(data.url);
  const publicSupabaseUrl = new URL(getSupabasePublicConfig().url);
  authorizationUrl.protocol = publicSupabaseUrl.protocol;
  authorizationUrl.hostname = publicSupabaseUrl.hostname;
  authorizationUrl.port = publicSupabaseUrl.port;
  return redirect(authorizationUrl.toString(), 303);
};
