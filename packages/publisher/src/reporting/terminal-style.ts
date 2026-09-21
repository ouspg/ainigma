type TerminalStyleOptions = {
  readonly isTerminal: boolean;
  readonly noColor: string | undefined;
  readonly forceColor: string | undefined;
};

export type TerminalStyle = {
  readonly success: (text: string) => string;
  readonly warning: (text: string) => string;
  readonly failure: (text: string) => string;
  readonly progress: (text: string) => string;
};

const ansi = {
  reset: "\u001B[0m",
  green: "\u001B[32m",
  yellow: "\u001B[33m",
  red: "\u001B[31m",
  cyan: "\u001B[36m",
} as const;

function colorsEnabled({ isTerminal, noColor, forceColor }: TerminalStyleOptions): boolean {
  if (noColor !== undefined && noColor.length > 0) return false;
  if (forceColor !== undefined) return forceColor !== "0";
  return isTerminal;
}

function color(code: string, enabled: boolean): (text: string) => string {
  return enabled ? (text) => `${code}${text}${ansi.reset}` : (text) => text;
}

export function terminalStyle(options: TerminalStyleOptions): TerminalStyle {
  const enabled = colorsEnabled(options);
  return {
    success: color(ansi.green, enabled),
    warning: color(ansi.yellow, enabled),
    failure: color(ansi.red, enabled),
    progress: color(ansi.cyan, enabled),
  };
}
