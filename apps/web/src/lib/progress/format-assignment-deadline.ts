import type { Locale } from "../i18n";

export function formatAssignmentDeadline(value: string, locale: Locale): string {
  const language = locale === "fi" ? "fi-FI" : "en-GB";
  const options: Intl.DateTimeFormatOptions = {
    day: "numeric",
    month: "short",
    year: "numeric",
    hour: "2-digit",
    minute: "2-digit",
    timeZoneName: "short",
  };
  const deadline = new Date(value);
  const local = new Intl.DateTimeFormat(language, options).format(deadline);
  const utc = new Intl.DateTimeFormat(language, { ...options, timeZone: "UTC" }).format(deadline);
  return local === utc ? utc : `${local} (${utc})`;
}
