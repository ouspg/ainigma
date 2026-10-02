import type { APIRoute } from "astro";
import { authFailureFromSupabaseError } from "../../lib/auth/errors";
import { redirectAuthFailure, safeNextPath } from "../../lib/auth/redirects";
import { getLocale } from "../../lib/i18n";
import { routes } from "../../lib/routes";
import { readBoundedForm } from "../../lib/http/request-body";
import { getSupabasePublicConfig } from "../../lib/supabase/config";
import { getServerSupabaseClient } from "../../lib/supabase/server";

export const prerender = false;

export const POST: APIRoute = async (context) => {
  const { redirect, request } = context;
  const requestUrl = new URL(request.url);
  const body = await readBoundedForm(request);
  if ("response" in body) return body.response;
  const formData = body.data;
  const submittedNext = formData.get("next");
  const next = safeNextPath(typeof submittedNext === "string" ? submittedNext : null);
  const submittedLocale = formData.get("locale");
  const locale = getLocale(typeof submittedLocale === "string" ? submittedLocale : undefined);
  const callbackUrl = new URL(routes.authCallback.path(), requestUrl.origin);
  callbackUrl.searchParams.set("next", next);
  callbackUrl.searchParams.set("locale", locale);

  const supabase = getServerSupabaseClient(context);
  const { data, error } = await supabase.auth.signInWithOAuth({
    provider: "github",
    options: {
      redirectTo: callbackUrl.toString(),
    },
  });

  if (error) {
    return redirectAuthFailure(context, authFailureFromSupabaseError(error), next, locale, 303);
  }
  if (!data.url) {
    return redirectAuthFailure(context, { kind: "missingAuthorizationUrl" }, next, locale, 303);
  }

  const authorizationUrl = new URL(data.url);
  const publicSupabaseUrl = new URL(getSupabasePublicConfig().url);
  authorizationUrl.protocol = publicSupabaseUrl.protocol;
  authorizationUrl.hostname = publicSupabaseUrl.hostname;
  authorizationUrl.port = publicSupabaseUrl.port;
  return redirect(authorizationUrl.toString(), 303);
};
