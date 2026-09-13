import academicThemeStylesheet from "./academic.generated.css?url";
import terminalThemeStylesheet from "./terminal.generated.css?url";

export const colorModes = ["system", "light", "dark"] as const;
export type ColorMode = (typeof colorModes)[number];

export const DEFAULT_COLOR_MODE: ColorMode = "system";

/** What every theme entry provides to the appearance runtime. */
export type ThemeDefinition = {
  /** `data-astryx-theme` value the theme's generated CSS is scoped to. */
  readonly astryxThemeName: string;
  /** Fingerprinted stylesheet URL linked while the theme is active. */
  readonly stylesheet: string;
};

/**
 * The themes the app offers. Adding or removing one is a change to this map;
 * every other theme-aware place is typed against {@link ThemeId}.
 */
export const THEMES = {
  academic: {
    astryxThemeName: "ainigma-academic",
    stylesheet: academicThemeStylesheet,
  },
  terminal: {
    astryxThemeName: "ainigma-terminal",
    stylesheet: terminalThemeStylesheet,
  },
} as const satisfies Record<string, ThemeDefinition>;

export type ThemeId = keyof typeof THEMES;

/** The keys of a literal object are exactly its ids. */
export const THEME_IDS = Object.keys(THEMES) as ThemeId[];

export const DEFAULT_THEME_ID: ThemeId = "academic";

/** One theme in one color mode: the preference stored in the appearance cookie. */
export type Appearance = {
  readonly appearanceTheme: ThemeId;
  readonly colorMode: ColorMode;
};

export const DEFAULT_APPEARANCE: Appearance = {
  appearanceTheme: DEFAULT_THEME_ID,
  colorMode: DEFAULT_COLOR_MODE,
};

/**
 * Every accepted `theme.mode` value mapped to a constant built from the unions
 * above, so parsing can only ever return one of these table values.
 */
export const APPEARANCE_VALUES: Readonly<Record<string, Appearance>> = Object.fromEntries(
  THEME_IDS.flatMap((appearanceTheme) =>
    colorModes.map((colorMode): [string, Appearance] => [
      `${appearanceTheme}.${colorMode}`,
      { appearanceTheme, colorMode },
    ]),
  ),
);

export function isThemeId(value: unknown): value is ThemeId {
  return typeof value === "string" && Object.hasOwn(THEMES, value);
}

export function isColorMode(value: unknown): value is ColorMode {
  return typeof value === "string" && colorModes.includes(value as ColorMode);
}
