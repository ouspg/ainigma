import { useEffect, useState } from "react";
import { Button } from "@astryxdesign/core/Button";
import { useTranslator } from "@astryxdesign/core/i18n";
import { Menu } from "lucide-react";
import type { Locale } from "../../lib/i18n";
import {
  MOBILE_NAV_REQUEST_EVENT,
  MOBILE_NAV_STATE_EVENT,
  type MobileNavRequestDetail,
  type MobileNavStateDetail,
} from "../../lib/learning/mobile-navigation";
import AstryxIntlProvider from "./AstryxIntlProvider";

interface Props {
  locale: Locale;
}

function MobileNavToggleContent() {
  const translateAstryx = useTranslator();
  const [isOpen, setIsOpen] = useState(false);

  useEffect(() => {
    const synchronize = (event: Event) => {
      setIsOpen((event as CustomEvent<MobileNavStateDetail>).detail.isOpen);
    };

    window.addEventListener(MOBILE_NAV_STATE_EVENT, synchronize);
    return () => window.removeEventListener(MOBILE_NAV_STATE_EVENT, synchronize);
  }, []);

  const requestNavigation = () => {
    const nextIsOpen = !isOpen;
    setIsOpen(nextIsOpen);
    window.dispatchEvent(
      new CustomEvent<MobileNavRequestDetail>(MOBILE_NAV_REQUEST_EVENT, {
        detail: { isOpen: nextIsOpen },
      }),
    );
  };

  return (
    <Button
      aria-controls="ainigma-mobile-navigation"
      aria-expanded={isOpen}
      className="learning-mobile-nav-toggle"
      data-testid="mobile-nav-toggle"
      icon={<Menu size={20} aria-hidden="true" />}
      isIconOnly
      label={translateAstryx("@astryx.mobileNav.toggle.open")}
      onClick={requestNavigation}
      variant="ghost"
    />
  );
}

export default function MobileNavToggle({ locale }: Props) {
  return (
    <AstryxIntlProvider locale={locale}>
      <MobileNavToggleContent />
    </AstryxIntlProvider>
  );
}
