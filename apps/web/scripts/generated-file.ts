import { existsSync, readFileSync, writeFileSync } from "node:fs";

/**
 * Write a generated file only when its content changed.
 * Stable mtimes keep the dev watcher and build caches from invalidating needlessly.
 */
export function writeGeneratedFile(file: string, content: string): boolean {
  if (existsSync(file) && readFileSync(file, "utf8") === content) return false;
  writeFileSync(file, content);
  return true;
}
