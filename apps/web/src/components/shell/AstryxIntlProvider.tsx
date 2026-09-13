import { useEffect, useState, type ReactNode } from "react";
import { InternationalizationProvider } from "@astryxdesign/core/i18n";
import { loadAstryxMessages, type AstryxMessages } from "../../lib/astryx-i18n";
import { getAstryxLocale, type Locale } from "../../lib/i18n";

interface Props {
  children: ReactNode;
  locale: Locale;
  messages?: AstryxMessages | undefined;
}

/**
 * The single place the Astryx message catalog is wired in. Server-rendered
 * callers pass the messages they loaded during the request; hydrated islands
 * start from the bundled English defaults and load the catalog afterwards.
 */
export default function AstryxIntlProvider({ children, locale, messages }: Props) {
  const astryxLocale = getAstryxLocale(locale);
  const [loaded, setLoaded] = useState<AstryxMessages>();

  useEffect(() => {
    if (messages !== undefined) return;

    let cancelled = false;
    void loadAstryxMessages(locale).then((catalog) => {
      if (!cancelled) setLoaded(catalog);
    });
    return () => {
      cancelled = true;
    };
  }, [locale, messages]);

  const catalog = messages ?? loaded;

  return (
    <InternationalizationProvider
      locale={astryxLocale}
      {...(catalog === undefined ? {} : { messages: catalog })}
    >
      {children}
    </InternationalizationProvider>
  );
}
