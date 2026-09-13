import { en } from "./en";
import { fi } from "./fi";
import type { AppMessages } from "./messages";

export type { AppMessages };

export const locales = ["en", "fi"] as const;
export type Locale = (typeof locales)[number];
export const defaultLocale: Locale = "en";

export const appMessages: Record<Locale, AppMessages> = { en, fi };

export function getMessages(locale: Locale): AppMessages {
  return appMessages[locale];
}

export function getLocale(value: string | undefined): Locale {
  return value?.toLowerCase().startsWith("fi") ? "fi" : "en";
}

export function getAstryxLocale(locale: Locale): "en" | "fi-FI" {
  return locale === "fi" ? "fi-FI" : "en";
}

export function getOtherLocale(locale: Locale): Locale {
  return locale === "fi" ? "en" : "fi";
}
