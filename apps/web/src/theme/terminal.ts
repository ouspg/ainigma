import {
  terminalColors,
  terminalRadii,
  terminalShadows,
  terminalTypography,
} from "@ainigma/design-tokens/terminal";
import { academicTheme } from "./academic.ts";
import { createTheme } from "./create-theme.ts";

/**
 * A restrained terminal-inspired alternative to the default academic theme.
 * Body copy stays highly readable while headings, geometry, and color carry
 * the technical character. Shared tokens and component styles are inherited
 * from `academicTheme`; only the deltas live here.
 */
export const terminalTheme = createTheme({
  name: "ainigma-terminal",
  extends: academicTheme,
  colors: terminalColors,
  typography: terminalTypography,
  radii: terminalRadii,
  shadows: terminalShadows,
  components: {
    button: {
      "variant:secondary": {
        backgroundColor: "var(--color-accent-muted)",
        borderColor: "var(--color-accent)",
        color: "var(--color-text-accent)",
        ":hover": {
          backgroundColor: "var(--color-accent-muted)",
        },
      },
    },
    card: {
      base: {
        borderColor: "var(--color-border-emphasized)",
        boxShadow: "var(--shadow-low)",
      },
    },
  },
});
