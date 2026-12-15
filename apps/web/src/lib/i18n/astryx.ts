import { InternationalizationProvider } from "@astryxdesign/core/i18n";
import type { ComponentProps } from "react";
import { getAstryxLocale, type Locale } from "./index";

export type AstryxMessages = NonNullable<
  ComponentProps<typeof InternationalizationProvider>["messages"]
>;

/**
 * The build flag omits the Finnish catalog when Finnish routes are disabled.
 * When enabled, the catalog loads on demand for the Finnish locale.
 */
export async function loadAstryxMessages(locale: Locale): Promise<AstryxMessages | undefined> {
  if (import.meta.env?.AINIGMA_BUILD_FINNISH !== true || getAstryxLocale(locale) !== "fi-FI") {
    return undefined;
  }

  const { default: fiFI } = await import("@astryxdesign/core/locales/fi-FI.json");
  return { "fi-FI": fiFI };
}
