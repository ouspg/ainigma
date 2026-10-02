import { safeProtocolCode } from "../observability/request-tracing";
import type { APIContext } from "astro";
import type { Locale } from "../i18n";
import { localizedPath, routes, type AppPath } from "../routes";
import {
  loginNoticeQueryValues,
  loginNoticeForFailure,
  type AuthFailure,
  type LoginNotice,
} from "./errors";

export const defaultAuthenticatedPath = routes.desk.path();

export function safeInternalPath(value: string | null | undefined, fallback: AppPath): AppPath {
  if (!value || !value.startsWith("/") || value.startsWith("//")) {
    return fallback;
  }

  try {
    const base = new URL("https://redirect.invalid");
    const candidate = new URL(value, base);
    if (candidate.origin !== base.origin) return fallback;
    return `${candidate.pathname}${candidate.search}${candidate.hash}` as AppPath;
  } catch {
    return fallback;
  }
}

export function safeNextPath(value: string | null | undefined): AppPath {
  return safeInternalPath(value, defaultAuthenticatedPath);
}

function loginRedirectPath(locale: Locale, next: AppPath, notice?: LoginNotice): AppPath {
  const query = new URLSearchParams({ next });
  if (notice) {
    query.set(notice === "sessionInvalidated" ? "reason" : "error", loginNoticeQueryValues[notice]);
  }
  return `${localizedPath(locale, routes.login.path())}?${query}` as AppPath;
}

export function redirectAuthFailure(
  context: Pick<APIContext, "locals" | "redirect">,
  failure: AuthFailure,
  next: AppPath,
  locale: Locale,
  status: 302 | 303 = 302,
): Response {
  console.warn("[ainigma auth]", {
    event: "auth.failure",
    trace_id: context.locals.traceId,
    failure_kind: failure.kind,
    auth_code: "code" in failure ? safeProtocolCode(failure.code) : undefined,
    oauth_error: "error" in failure ? safeProtocolCode(failure.error) : undefined,
  });
  return context.redirect(loginRedirectPath(locale, next, loginNoticeForFailure(failure)), status);
}

export function signInPath(locale: Locale, requestUrl: URL, notice?: LoginNotice): AppPath {
  return loginRedirectPath(
    locale,
    safeNextPath(`${requestUrl.pathname}${requestUrl.search}`),
    notice,
  );
}
