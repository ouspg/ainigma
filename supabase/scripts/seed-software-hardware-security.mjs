import { readFile } from "node:fs/promises";
import { spawnSync } from "node:child_process";
import { parseAssignmentContract } from "../../packages/publisher/src/course/assignment-contract.ts";

const trackContract = new URL(
  "../../courses/software-hardware-security/track.toml",
  import.meta.url,
);

/**
 * The seed publishes exactly what `course publish-assignments` would: the
 * parser output for the bundled contract. Week 3 replays the original release
 * with its deadline; Week 4 is the follow-up release. The storage end-to-end
 * test passes the same variables to its copy of the seed.
 */
export async function seedAssignmentVariables() {
  const contract = parseAssignmentContract(await readFile(trackContract, "utf8"));
  if (!contract.ok) {
    throw new Error(`track.toml is not a valid assignment contract: ${contract.error.message}`);
  }
  const assignmentsIn = (groupKey) =>
    contract.value.assignments.filter((assignment) => assignment.group_key === groupKey);
  const week3 = assignmentsIn("week-03").map((assignment) => ({
    ...assignment,
    submission_deadline: "2026-12-13T23:59:59+02:00",
  }));
  const week4 = assignmentsIn("week-04");
  return {
    trackKey: contract.value.courseDefinitionKey,
    week3,
    week4,
    psqlArgs: [
      "-v",
      `week3_assignments_json=${JSON.stringify(week3)}`,
      "-v",
      `week4_assignments_json=${JSON.stringify(week4)}`,
    ],
  };
}

if (import.meta.main) {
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

  const { psqlArgs } = await seedAssignmentVariables();
  const result = spawnSync(
    "psql",
    [
      "postgresql://postgres:postgres@127.0.0.1:54322/postgres",
      "-v",
      "ON_ERROR_STOP=1",
      "-v",
      `dev_personas_json=${JSON.stringify(personas)}`,
      ...psqlArgs,
      "-f",
      "supabase/course-seeds/software-hardware-security.sql",
    ],
    { stdio: "inherit" },
  );

  if (result.error) {
    throw new Error(`Could not run psql: ${result.error.message}`);
  }
  process.exitCode = result.status ?? 1;
}
