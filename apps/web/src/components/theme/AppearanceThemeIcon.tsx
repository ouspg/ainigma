import { BookOpen, SquareTerminal } from "lucide-react";
import type { ThemeId } from "../../theme/theme-stylesheets";

interface Props {
  theme: ThemeId;
  size?: number;
}

/** One icon per theme; the Record keeps a new theme from silently borrowing one. */
const themeIcons: Record<ThemeId, typeof BookOpen> = {
  academic: BookOpen,
  terminal: SquareTerminal,
};

export default function AppearanceThemeIcon({ theme, size = 16 }: Props) {
  const Icon = themeIcons[theme];
  return <Icon size={size} aria-hidden="true" />;
}
