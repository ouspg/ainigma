import { useEffect, useRef } from "react";
import { useAnnounce, type AnnouncePoliteness } from "@astryxdesign/core/hooks";

/**
 * The message to announce when a banner's message moves from `previous` to `next`.
 * `previous` is undefined on the first render: content present on load is read
 * with the page, so only a later appearance or change is announced.
 */
export function bannerAnnouncement(
  previous: string | null | undefined,
  next: string | null,
): string | null {
  return previous !== undefined && next !== previous ? next : null;
}

/** Astryx Banners carry no live-region role, so asynchronous outcomes are spoken here. */
export function useAnnounceWhenShown(message: string | null, politeness: AnnouncePoliteness): void {
  const announce = useAnnounce({ hasReplace: true });
  const previous = useRef<string | null | undefined>(undefined);
  useEffect(() => {
    const announcement = bannerAnnouncement(previous.current, message);
    previous.current = message;
    if (announcement) announce(announcement, politeness);
  }, [announce, message, politeness]);
}
