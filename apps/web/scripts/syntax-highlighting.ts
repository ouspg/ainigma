import asm from "shiki/langs/asm.mjs";
import c from "shiki/langs/c.mjs";
import dockerfile from "shiki/langs/dockerfile.mjs";
import html from "shiki/langs/html.mjs";
import ini from "shiki/langs/ini.mjs";
import javascript from "shiki/langs/javascript.mjs";
import json from "shiki/langs/json.mjs";
import makefile from "shiki/langs/makefile.mjs";
import mermaid from "shiki/langs/mermaid.mjs";
import nix from "shiki/langs/nix.mjs";
import python from "shiki/langs/python.mjs";
import shellscript from "shiki/langs/shellscript.mjs";
import shellsession from "shiki/langs/shellsession.mjs";
import sql from "shiki/langs/sql.mjs";

/** Shared Shiki names used by Astro's Markdown renderer and generated previews. */
export const shikiThemes = {
  "academic-light": "github-light",
  "academic-dark": "github-dark",
  "terminal-light": "vitesse-light",
  "terminal-dark": "vitesse-dark",
} as const;

export const shikiLanguageAliases = {
  bash: "shellscript",
  console: "shellsession",
  sh: "shellscript",
  shell: "shellscript",
  txt: "text",
} as const;

const shikiLanguageModules = {
  asm,
  c,
  dockerfile,
  html,
  ini,
  javascript,
  json,
  makefile,
  mermaid,
  nix,
  python,
  shellscript,
  shellsession,
  sql,
} as const;

type GrammarLanguage = keyof typeof shikiLanguageModules;

/** Explicit grammar registrations used by Astro's Markdown renderer. */
export const shikiGrammars = Object.values(shikiLanguageModules).flat();

/** Supported normalized names, including Shiki's built-in plain-text fallback. */
export const shikiLanguages = [
  ...(Object.keys(shikiLanguageModules) as GrammarLanguage[]),
  "text",
] as const;

type ShikiLanguage = (typeof shikiLanguages)[number];

export function normalizeShikiLanguage(language: string | undefined): ShikiLanguage {
  const candidate = language?.trim().toLowerCase() || "text";
  const aliased = shikiLanguageAliases[candidate as keyof typeof shikiLanguageAliases] ?? candidate;
  if (!(shikiLanguages as readonly string[]).includes(aliased)) {
    throw new Error(
      `Unsupported assignment file language '${language}'; add it to scripts/syntax-highlighting.ts`,
    );
  }
  return aliased as ShikiLanguage;
}
