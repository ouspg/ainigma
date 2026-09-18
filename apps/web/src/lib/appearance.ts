import {
  APPEARANCE_VALUES,
  DEFAULT_APPEARANCE,
  THEMES,
  type Appearance,
} from "../theme/theme-stylesheets";
import { cookieAttributes, cookieName, readCookie, type CookieSource } from "./cookies";

/** Base cookie name; the shared policy adds the build's security prefix. */
const APPEARANCE_COOKIE_BASE_NAME = "ainigma-appearance";

const APPEARANCE_COOKIE_MAX_AGE_SECONDS = 60 * 60 * 24 * 365;

/** The name this build writes, reads, and inlines into the pre-paint script. */
export const APPEARANCE_COOKIE_NAME = cookieName(APPEARANCE_COOKIE_BASE_NAME);

/** The one stylesheet link the layout points at the active theme. */
export const APPEARANCE_STYLESHEET_SELECTOR = "link[data-appearance-stylesheet]";

export function serializeAppearance({ appearanceTheme, colorMode }: Appearance): string {
  return `${appearanceTheme}.${colorMode}`;
}

/**
 * The exact cookie string written to `document.cookie`. The name and flags come
 * from the shared cookie policy, so the server reads the very same identity.
 */
export function appearanceCookie(appearance: Appearance): string {
  return [
    `${APPEARANCE_COOKIE_NAME}=${serializeAppearance(appearance)}`,
    cookieAttributes(APPEARANCE_COOKIE_MAX_AGE_SECONDS),
  ].join("; ");
}

/** Reads the appearance cookie, ignoring any name this build does not write. */
export function readAppearanceCookie(source: CookieSource): unknown {
  return readCookie(source, APPEARANCE_COOKIE_BASE_NAME);
}

/**
 * Parses the `theme.mode` cookie value — or any other untrusted appearance
 * input, such as a cross-tab message. Anything outside the registered values
 * falls back to the default appearance.
 */
export function parseAppearance(value: unknown): Appearance {
  if (typeof value !== "string") return DEFAULT_APPEARANCE;

  const appearance = Object.hasOwn(APPEARANCE_VALUES, value) ? APPEARANCE_VALUES[value] : undefined;
  return appearance ?? DEFAULT_APPEARANCE;
}

/**
 * Resolves the appearance for a request. Prerendered pages have no request to
 * read from, so they take the default and let the inlined pre-paint script
 * apply the visitor's stored preference.
 */
export function readRequestAppearance(isPrerendered: boolean, cookies: CookieSource): Appearance {
  return isPrerendered ? DEFAULT_APPEARANCE : parseAppearance(readAppearanceCookie(cookies));
}

/** Reads the appearance already applied to the current document. */
export function readDocumentAppearance(): Appearance {
  if (typeof document === "undefined") return DEFAULT_APPEARANCE;

  const appearanceTheme = document.documentElement.dataset.appearanceTheme ?? "";
  const colorMode = document.documentElement.dataset.colorMode ?? "system";
  return parseAppearance(`${appearanceTheme}.${colorMode}`);
}

/** Applies the appearance to `<html>` and points the theme stylesheet at it. */
export function applyAppearanceToDocument({ appearanceTheme, colorMode }: Appearance): void {
  if (typeof document === "undefined") return;

  const theme = THEMES[appearanceTheme];
  const root = document.documentElement;
  root.dataset.appearanceTheme = appearanceTheme;
  root.dataset.astryxTheme = theme.astryxThemeName;

  if (colorMode === "system") {
    delete root.dataset.colorMode;
    root.removeAttribute("data-theme");
  } else {
    root.dataset.colorMode = colorMode;
    root.setAttribute("data-theme", colorMode);
  }

  const stylesheet = document.querySelector<HTMLLinkElement>(APPEARANCE_STYLESHEET_SELECTOR);
  if (stylesheet && stylesheet.getAttribute("href") !== theme.stylesheet) {
    // Swapping the href drops the previous theme CSS until the new sheet
    // loads; the bundled Astryx defaults bridge that gap.
    stylesheet.setAttribute("href", theme.stylesheet);
  }
}

/** Persists the appearance, applies it, and notifies other tabs. */
export function applyAppearance(appearance: Appearance): void {
  if (typeof document === "undefined") return;

  document.cookie = appearanceCookie(appearance);
  applyAppearanceToDocument(appearance);
  broadcastAppearance(appearance);
}

const APPEARANCE_CHANNEL_NAME = "ainigma:appearance";

/** BroadcastChannel does not deliver to the tab that posted, which updates itself. */
function broadcastAppearance(appearance: Appearance): void {
  if (typeof BroadcastChannel === "undefined") return;

  const channel = new BroadcastChannel(APPEARANCE_CHANNEL_NAME);
  channel.postMessage(serializeAppearance(appearance));
  channel.close();
}

/** Follows appearance changes made in other tabs; returns an unsubscribe function. */
export function subscribeToAppearance(listener: (appearance: Appearance) => void): () => void {
  if (typeof BroadcastChannel === "undefined") return () => {};

  const channel = new BroadcastChannel(APPEARANCE_CHANNEL_NAME);
  channel.addEventListener("message", (event: MessageEvent<unknown>) => {
    listener(parseAppearance(event.data));
  });
  return () => {
    channel.close();
  };
}
