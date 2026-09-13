import { describe, expect, it } from "vite-plus/test";
import {
  APPEARANCE_COOKIE_NAME,
  appearanceCookie,
  parseAppearance,
  readAppearanceCookie,
  serializeAppearance,
} from "./appearance";
import { COOKIE_SECURE } from "./cookies";
import {
  APPEARANCE_VALUES,
  colorModes,
  DEFAULT_APPEARANCE,
  DEFAULT_THEME_ID,
  isColorMode,
  isThemeId,
  THEME_IDS,
  THEMES,
} from "../theme/theme-stylesheets";

describe("appearance cookie", () => {
  it("round-trips every registered theme and color mode", () => {
    for (const appearanceTheme of THEME_IDS) {
      for (const colorMode of colorModes) {
        const appearance = { appearanceTheme, colorMode } as const;
        const value = serializeAppearance(appearance);
        expect(APPEARANCE_VALUES[value]).toEqual(appearance);
        expect(parseAppearance(value)).toEqual(appearance);
      }
    }
  });

  it("maps accepted values to constants of the registered unions", () => {
    expect(Object.keys(APPEARANCE_VALUES)).toHaveLength(THEME_IDS.length * colorModes.length);
    for (const [value, appearance] of Object.entries(APPEARANCE_VALUES)) {
      expect(value).toBe(serializeAppearance(appearance));
      expect(isThemeId(appearance.appearanceTheme)).toBe(true);
      expect(isColorMode(appearance.colorMode)).toBe(true);
    }
  });

  it("falls back to the default appearance for unrecognised input", () => {
    const rejected = [
      undefined,
      42,
      "",
      "academic",
      ".dark",
      "terminal.sepia",
      "hacker",
      "__proto__",
      "constructor.prototype",
    ];
    for (const value of rejected) {
      expect(parseAppearance(value)).toEqual(DEFAULT_APPEARANCE);
    }
  });

  it("writes the strictest cookie attributes this build allows", () => {
    const appearance = {
      appearanceTheme: "academic",
      colorMode: "dark",
    } as const;

    expect(APPEARANCE_COOKIE_NAME).toBe(
      COOKIE_SECURE ? "__Host-ainigma-appearance" : "ainigma-appearance",
    );

    const cookie = appearanceCookie(appearance);
    expect(cookie).toContain(`${APPEARANCE_COOKIE_NAME}=academic.dark`);
    expect(cookie).toContain("Path=/");
    expect(cookie).toContain("Max-Age=");
    expect(cookie).toContain("SameSite=Strict");
    expect(cookie).not.toContain("Domain=");
    // The http dev server rejects `Secure`, so that build drops the flag (and
    // with it the `__Host-` prefix that requires it); nothing else changes.
    expect(cookie.includes("Secure")).toBe(COOKIE_SECURE);
  });

  it("reads only the cookie name this build writes", () => {
    const otherName = COOKIE_SECURE ? "ainigma-appearance" : "__Host-ainigma-appearance";
    const source = (values: Record<string, string>) => ({
      get: (name: string) => {
        const value = values[name];
        return value === undefined ? undefined : { value };
      },
    });

    expect(readAppearanceCookie(source({ [otherName]: "terminal.dark" }))).toBeUndefined();

    const value = "terminal.dark";
    const accepted = readAppearanceCookie(source({ [APPEARANCE_COOKIE_NAME]: value }));
    expect(accepted).toBe(value);
    expect(parseAppearance(accepted)).toEqual({
      appearanceTheme: "terminal",
      colorMode: "dark",
    });
  });
});

describe("theme registry", () => {
  it("declares one distinct entry per theme id", () => {
    expect(THEME_IDS).toEqual(Object.keys(THEMES));
    expect(Object.hasOwn(THEMES, DEFAULT_THEME_ID)).toBe(true);
    const astryxThemeNames = THEME_IDS.map((id) => THEMES[id].astryxThemeName);
    expect(new Set(astryxThemeNames).size).toBe(THEME_IDS.length);
  });

  it("validates theme and color mode ids", () => {
    expect(isThemeId("academic")).toBe(true);
    expect(isThemeId("terminal-green")).toBe(false);
    expect(isColorMode("dark")).toBe(true);
    expect(isColorMode("sepia")).toBe(false);
  });
});
