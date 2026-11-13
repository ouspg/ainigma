// Fails when the declarative schema and the migrations disagree.
//
// The Supabase CLI has no check-only mode: it writes the difference as a new
// migration. This script reports that file and exits non-zero, leaving it in
// place for review, since generating it is also the fix. Apply it locally with
// `vp exec supabase migration up --local`.
import { spawnSync } from "node:child_process";
import { readdirSync } from "node:fs";
import { fileURLToPath } from "node:url";

const migrations = fileURLToPath(new URL("../migrations/", import.meta.url));
const before = new Set(readdirSync(migrations));
const sync = spawnSync(
  "vp",
  ["exec", "supabase", "db", "schema", "declarative", "sync", "--no-apply", "--strict-coverage"],
  { encoding: "utf8" },
);
if (sync.status !== 0) {
  console.error(sync.stdout + sync.stderr);
  process.exit(sync.status ?? 1);
}
const generated = readdirSync(migrations).filter((name) => !before.has(name));
if (generated.length > 0) {
  console.error(
    `Schema drift: supabase/schemas differs from supabase/migrations.\n` +
      `The CLI generated ${generated.map((name) => `supabase/migrations/${name}`).join(", ")}.\n` +
      `Review it, then apply it locally with: vp exec supabase migration up --local`,
  );
  process.exit(1);
}
console.log("Schema and migrations agree.");
