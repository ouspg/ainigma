import { neutralTheme } from "@astryxdesign/theme-neutral";
import {
  academicColors,
  academicRadii,
  academicShadows,
  academicTypography,
} from "@ainigma/design-tokens/academic";
import { createTheme } from "./create-theme.ts";

/**
 * A restrained, high-contrast academic theme and the base every other theme
 * extends. The generated CSS is committed so Astro can paint the first frame
 * without waiting for React hydration.
 */
export const academicTheme = createTheme({
  name: "ainigma-academic",
  extends: neutralTheme,
  colors: academicColors,
  typography: academicTypography,
  radii: academicRadii,
  shadows: academicShadows,
  components: {
    button: {
      base: {
        borderRadius: "var(--radius-element)",
      },
    },
    card: {
      base: {
        borderColor: "var(--color-border)",
        boxShadow: "none",
      },
    },
    "nav-icon": {
      base: {
        backgroundColor: "var(--color-accent-muted)",
        color: "var(--color-text-accent)",
      },
    },
    banner: {
      "status:info": {
        "--color-accent-muted": "color-mix(in srgb, var(--color-text-accent) 16%, transparent)",
        "--color-text-primary": "var(--color-text-accent)",
        "--color-text-secondary": "var(--color-text-accent)",
        "--color-accent": "var(--color-text-accent)",
      },
    },
    "progress-bar": {
      "variant:accent": {
        "--color-accent": "var(--color-text-accent)",
      },
    },
    "status-dot": {
      "variant:accent": {
        backgroundColor: "var(--color-text-accent)",
      },
    },
  },
});
