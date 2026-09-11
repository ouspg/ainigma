import {
  defineTheme,
  type ComponentStyleMap,
  type DefinedTheme,
  type TokenName,
  type TokenValue,
  type TypographyConfig,
} from "@astryxdesign/core/theme";
import type { ColorPair } from "@ainigma/design-tokens/academic";

/**
 * Semantic color roles every Ainigma theme provides, mapped to the Astryx
 * tokens they fill. Text roles also fill their icon counterpart so text and
 * icon colors stay in sync.
 */
const colorTokenNames = {
  accent: ["--color-accent"],
  accentMuted: ["--color-accent-muted"],
  textAccent: ["--color-text-accent", "--color-icon-accent"],
  onAccent: ["--color-on-accent"],
  backgroundBody: ["--color-background-body"],
  backgroundSurface: ["--color-background-surface"],
  backgroundCard: ["--color-background-card"],
  backgroundPopover: ["--color-background-popover"],
  backgroundMuted: ["--color-background-muted"],
  textPrimary: ["--color-text-primary", "--color-icon-primary"],
  textSecondary: ["--color-text-secondary", "--color-icon-secondary"],
  textDisabled: ["--color-text-disabled", "--color-icon-disabled"],
  border: ["--color-border"],
  borderEmphasized: ["--color-border-emphasized"],
  shadow: ["--color-shadow"],
} as const satisfies Record<string, readonly TokenName[]>;

type ThemeColors = Record<keyof typeof colorTokenNames, ColorPair>;

interface ThemeSource {
  name: string;
  /** Base theme whose tokens and component styles this theme builds on. */
  extends: DefinedTheme;
  colors: ThemeColors;
  typography: TypographyConfig;
  radii: {
    inner: string;
    element: string;
    container: string;
    page: string;
  };
  shadows: {
    low: string;
    medium: string;
  };
  /** Component tweaks; everything not listed is inherited from the base theme. */
  components?: ComponentStyleMap;
}

/**
 * Builds a theme from one design-token set, translating semantic names into
 * Astryx tokens in a single place. Themes declare only their values and
 * component tweaks; everything shared comes in through `extends`.
 */
export function createTheme({
  name,
  extends: base,
  colors,
  typography,
  radii,
  shadows,
  components,
}: ThemeSource): DefinedTheme {
  const tokens: Partial<Record<TokenName, TokenValue>> = {
    "--radius-inner": radii.inner,
    "--radius-element": radii.element,
    "--radius-container": radii.container,
    "--radius-page": radii.page,
    "--shadow-low": shadows.low,
    "--shadow-med": shadows.medium,
  };

  for (const role of Object.keys(colorTokenNames) as Array<keyof ThemeColors>) {
    for (const tokenName of colorTokenNames[role]) {
      tokens[tokenName] = colors[role];
    }
  }

  return defineTheme({
    name,
    extends: base,
    typography,
    tokens,
    ...(components ? { components } : {}),
  });
}
