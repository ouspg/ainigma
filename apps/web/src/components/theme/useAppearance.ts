import { useCallback, useEffect, useState } from "react";
import {
  applyAppearance,
  applyAppearanceToDocument,
  subscribeToAppearance,
} from "../../lib/appearance";
import type { Appearance, ColorMode, ThemeId } from "../../theme/theme-stylesheets";

export interface AppearanceState {
  appearanceTheme: ThemeId;
  colorMode: ColorMode;
  setAppearanceTheme: (theme: ThemeId) => void;
  setColorMode: (mode: ColorMode) => void;
}

/**
 * React-side view of the appearance stored in the appearance cookie.
 *
 * The initial value arrives from the server render, so the first client render
 * matches the server markup. Every write goes through applyAppearance, the one
 * path that refreshes the cookie, `<html>`, the theme stylesheet, and the other
 * tabs listening on the appearance channel.
 */
export function useAppearance(initialAppearance: Appearance): AppearanceState {
  const [appearance, setAppearance] = useState(initialAppearance);

  useEffect(
    () =>
      subscribeToAppearance((next) => {
        applyAppearanceToDocument(next);
        setAppearance(next);
      }),
    [],
  );

  const setAppearanceTheme = useCallback(
    (appearanceTheme: ThemeId) => {
      const next = { ...appearance, appearanceTheme };
      applyAppearance(next);
      setAppearance(next);
    },
    [appearance],
  );

  const setColorMode = useCallback(
    (colorMode: ColorMode) => {
      const next = { ...appearance, colorMode };
      applyAppearance(next);
      setAppearance(next);
    },
    [appearance],
  );

  return { ...appearance, setAppearanceTheme, setColorMode };
}
