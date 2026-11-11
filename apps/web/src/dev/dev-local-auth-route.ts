import type { APIRoute } from "astro";
import { authFailureFromSupabaseError } from "../lib/auth/errors";
import { redirectAuthFailure, safeNextPath } from "../lib/auth/redirects";
import { markPrivateNoStore } from "../lib/http/response-cache";
import { readBoundedForm } from "../lib/http/request-body";
import { getLocale } from "../lib/i18n";
import { getServerSupabaseClient } from "../lib/supabase/server";
import { isLocalAuthEnabled } from "./dev-local-auth";
import { createLocalSupabaseAdmin, getLocalAuthPersona } from "./dev-local-auth-server";

export const POST: APIRoute = async (context) => {
  const { redirect, request, url } = context;
  const isLoopbackHost = ["localhost", "127.0.0.1", "[::1]", "::1"].includes(url.hostname);

  if (!isLocalAuthEnabled() || !isLoopbackHost) {
    return markPrivateNoStore(new Response("Not found", { status: 404 }));
  }

  const body = await readBoundedForm(request);
  if ("response" in body) return markPrivateNoStore(body.response);
  const form = body.data;
  const personaKey = form.get("persona");
  const persona = getLocalAuthPersona(typeof personaKey === "string" ? personaKey : null);
  if (!persona) {
    return markPrivateNoStore(new Response("Unknown local auth persona.", { status: 400 }));
  }

  try {
    const { data, error } = await createLocalSupabaseAdmin().auth.admin.generateLink({
      type: "magiclink",
      email: persona.email,
    });

    if (error || !data?.properties?.hashed_token || data.user?.id !== persona.userId) {
      return markPrivateNoStore(
        new Response("Unable to create local auth session.", { status: 503 }),
      );
    }

    // The token hash is verified here, in the development-only route, so the
    // production OAuth callback never accepts an unbound magic-link credential.
    const next = form.get("next");
    const submittedLocale = form.get("locale");
    const nextPath = safeNextPath(typeof next === "string" ? next : null);
    const locale = getLocale(typeof submittedLocale === "string" ? submittedLocale : undefined);
    const { error: verifyError } = await getServerSupabaseClient(context).auth.verifyOtp({
      token_hash: data.properties.hashed_token,
      type: "magiclink",
    });
    if (verifyError) {
      return markPrivateNoStore(
        redirectAuthFailure(
          context,
          authFailureFromSupabaseError(verifyError),
          nextPath,
          locale,
          303,
        ),
      );
    }
    return markPrivateNoStore(redirect(nextPath, 303));
  } catch {
    return markPrivateNoStore(new Response("Local auth is not configured.", { status: 503 }));
  }
};
