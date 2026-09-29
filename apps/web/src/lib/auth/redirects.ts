import type { Locale } from "../i18n";
import { localizedPath, routes, type AppPath } from "../routes";
import { authErrorQueryValues, loginAuthErrorForFailure, type AuthFailure } from "./errors";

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

export function authFailureRedirectPath(failure: AuthFailure, next: AppPath): AppPath {
  const error = authErrorQueryValues[loginAuthErrorForFailure(failure)];
  const query = new URLSearchParams({ error, next });
  return `${routes.login.path()}?${query}` as AppPath;
}

export type SignInReason = "session_invalid";

export function signInPath(locale: Locale, requestUrl: URL, reason?: SignInReason): AppPath {
  const next = safeNextPath(`${requestUrl.pathname}${requestUrl.search}`);
  const reasonParam = reason ? `&reason=${reason}` : "";
  return `${localizedPath(locale, routes.login.path())}?next=${encodeURIComponent(next)}${reasonParam}` as AppPath;
}
