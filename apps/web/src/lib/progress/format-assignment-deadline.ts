import type { Locale } from "../i18n";

export function formatAssignmentDeadline(value: string, locale: Locale): string {
  const language = locale === "fi" ? "fi-FI" : "en-GB";
  const options: Intl.DateTimeFormatOptions = {
    day: "numeric",
    month: locale === "fi" ? "numeric" : "short",
    year: "numeric",
    hour: "2-digit",
    minute: "2-digit",
    timeZone: "Europe/Helsinki",
    timeZoneName: "short",
  };
  return new Intl.DateTimeFormat(language, options).format(new Date(value));
}
