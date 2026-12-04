// Generate the range roles from the shared roles file. --check only verifies it.
import { existsSync, readFileSync, writeFileSync } from "node:fs";
import { repository } from "./projects.mjs";

const source = "supabase/roles.sql";
const target = "cyber-range/supabase/roles.sql";
const marker = "-- teaching only";
const roles = readFileSync(repository + source, "utf8").split("\n");
if (!roles.some((line) => line.trimEnd().endsWith(marker))) {
  throw new Error(`${source} marks no line with "${marker}"`);
}
const expected =
  `-- Generated from ${source} by \`vp run supabase:sync-range\`. Do not edit; edit the source.\n` +
  roles.filter((line) => !line.trimEnd().endsWith(marker)).join("\n");
if (!existsSync(repository + target) || readFileSync(repository + target, "utf8") !== expected) {
  if (process.argv.includes("--check")) {
    console.error(`${target} is stale. Run: vp run supabase:sync-range`);
    process.exit(1);
  }
  writeFileSync(repository + target, expected);
}
