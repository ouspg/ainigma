import { Monitor, Moon, Sun } from "lucide-react";
import type { ColorMode } from "../../theme/theme-stylesheets";

interface Props {
  mode: ColorMode;
  size?: number;
}

/** One icon per color mode; the Record keeps a new mode from silently borrowing one. */
const modeIcons: Record<ColorMode, typeof Monitor> = {
  system: Monitor,
  light: Sun,
  dark: Moon,
};

export default function ColorModeIcon({ mode, size = 16 }: Props) {
  const Icon = modeIcons[mode];
  return <Icon size={size} aria-hidden="true" />;
}
