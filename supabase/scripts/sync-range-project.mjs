// Generate the range roles from the shared roles file. --check only verifies it.
import { cpSync, existsSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { modules, projects, repository } from "./projects.mjs";

const source = "supabase/roles.sql";
const target = "cyber-range/supabase/roles.sql";
const marker = "-- teaching only";
const roles = readFileSync(repository + source, "utf8").split("\n");
if (!roles.some((line) => line.trimEnd().endsWith(marker))) {
  throw new Error(`${source} marks no line with "${marker}"`);
}
const expected =
  `-- Generated from ${source} by \`vp run supabase:sync-range\`. Do not edit; edit the source.\n` +
  roles
    .filter((line) => !line.trimEnd().endsWith(marker))
    .join("\n")
    // The retired NOLOGIN gateway role is referenced by historical migrations.
    // Current grants belong only to the API and existing ingress worker.
    .replace(
      "      ('ainigma_publisher'::name),",
      "      ('ainigma_range_api'::name),\n      ('ainigma_range_gateway'::name),\n$&",
    ) +
  "\n-- Keep the inherited public RPCs outside the range Data API.\ncreate schema if not exists range_public;\n";
if (!existsSync(repository + target) || readFileSync(repository + target, "utf8") !== expected) {
  if (process.argv.includes("--check")) {
    console.error(`${target} is stale. Run: vp run supabase:sync-range`);
    process.exit(1);
  }
  writeFileSync(repository + target, expected);
}

// pg-delta reads one directory recursively and skips directory symlinks.
// Stage from the authored modules immediately before planning a diff.
if (process.argv.includes("--stage")) {
  const stage = repository + "cyber-range/supabase/.temp/declarative";
  rmSync(stage, { recursive: true, force: true });
  for (const name of projects.range.modules) {
    cpSync(repository + modules[name], stage + "/" + name, { recursive: true });
  }
}
