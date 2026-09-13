import { InternationalizationProvider } from "@astryxdesign/core/i18n";
import type { ComponentProps } from "react";
import { features } from "../features";
import { getAstryxLocale, type Locale } from "./index";

export type AstryxMessages = NonNullable<
  ComponentProps<typeof InternationalizationProvider>["messages"]
>;

/**
 * The Finnish catalog is ~62 KB and only matters when the Finnish feature is
 * enabled, so it loads as a separate chunk instead of on every page. A static
 * import cannot be gated: `features.finnish` is computed at runtime, so the
 * bundler cannot fold the branch away.
 */
export async function loadAstryxMessages(locale: Locale): Promise<AstryxMessages | undefined> {
  if (!features.finnish || getAstryxLocale(locale) !== "fi-FI") return undefined;

  const { default: fiFI } = await import("@astryxdesign/core/locales/fi-FI.json");
  return { "fi-FI": fiFI };
}
