import { readFile } from "node:fs/promises";
import { spawnSync } from "node:child_process";

const personaPath = "supabase/dev-personas.json";
let personas;
try {
  personas = JSON.parse(await readFile(personaPath, "utf8"));
} catch (error) {
  throw new Error(
    `Could not read ${personaPath}: ${error instanceof Error ? error.message : "unknown error"}`,
  );
}

if (
  !Array.isArray(personas) ||
  !personas.some((persona) => persona?.key === "owner") ||
  !personas.some((persona) =>
    persona?.courseSeedMemberships?.some(
      (membership) => membership.offeringKey === "local" && membership.role === "instructor",
    ),
  ) ||
  !personas.some((persona) =>
    persona?.courseSeedMemberships?.some(
      (membership) => membership.offeringKey === "local" && membership.role === "participant",
    ),
  )
) {
  throw new Error(
    "dev-personas.json must define the owner, local instructor, and local participant offering memberships.",
  );
}

const result = spawnSync(
  "psql",
  [
    "postgresql://postgres:postgres@127.0.0.1:54322/postgres",
    "-v",
    "ON_ERROR_STOP=1",
    "-v",
    `dev_personas_json=${JSON.stringify(personas)}`,
    "-f",
    "supabase/course-seeds/software-hardware-security.sql",
  ],
  { stdio: "inherit" },
);

if (result.error) {
  throw new Error(`Could not run psql: ${result.error.message}`);
}
process.exitCode = result.status ?? 1;
