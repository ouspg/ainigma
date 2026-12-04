// Fails when a project's declarative schema and its migrations disagree.
//
// The Supabase CLI has no check-only mode: it writes the difference as a new
// migration. This script reports that file and exits non-zero, leaving it in
// place for review, since generating it is also the fix. Apply it locally with
// `vp exec supabase --workdir <project> migration up --local`.
// Run: node supabase/scripts/check-schema-drift.mjs [--project ainigma|range]
import { spawnSync } from "node:child_process";
import { readdirSync } from "node:fs";
import { projects, repository, selectedProject } from "./projects.mjs";

const project = selectedProject();
const workdir = projects[project].workdir;
const migrations = `${repository}${workdir}/supabase/migrations/`;
const before = new Set(readdirSync(migrations));
const task = project === "range" ? "range:supabase:schema:sync" : "supabase:schema:sync";
const sync = spawnSync("vp", ["run", task], { cwd: repository, encoding: "utf8" });
if (sync.status !== 0) {
  console.error(sync.stdout + sync.stderr);
  process.exit(sync.status ?? 1);
}
const generated = readdirSync(migrations).filter((name) => !before.has(name));
if (generated.length > 0) {
  console.error(
    `Schema drift: the ${project} declarative schema differs from its migrations.\n` +
      `The CLI generated ${generated.map((name) => `${workdir}/supabase/migrations/${name}`).join(", ")}.\n` +
      `Review it, then apply it locally with: vp exec supabase --workdir ${workdir} migration up --local`,
  );
  process.exit(1);
}
console.log(`${project}: schema and migrations agree.`);
