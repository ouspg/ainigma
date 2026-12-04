import { readFileSync } from "node:fs";
import { fileURLToPath } from "node:url";
import { writeGeneratedFile } from "./generated-file.ts";

const root = fileURLToPath(new URL("../../../", import.meta.url));
const read = (path) => readFileSync(new URL(path, import.meta.url), "utf8");
const write = (path, value) =>
  writeGeneratedFile(fileURLToPath(new URL(path, import.meta.url)), value);

const personas = JSON.parse(read("../../../supabase/dev-personas.json"));

if (!Array.isArray(personas) || personas.length === 0) {
  throw new Error("Expected at least one local auth persona.");
}

const keys = new Set();
for (const persona of personas) {
  if (!persona || typeof persona !== "object") {
    throw new Error("Every local auth persona must be an object.");
  }
  if (keys.has(persona.key)) {
    throw new Error(`Duplicate local auth persona: ${persona.key}`);
  }
  keys.add(persona.key);

  for (const field of [
    "key",
    "label",
    "description",
    "email",
    "userId",
    "identityId",
    "providerId",
    "profileLabel",
  ]) {
    if (typeof persona[field] !== "string" || persona[field].length === 0) {
      throw new Error(`Missing ${field} for local auth persona ${persona.key ?? "<unknown>"}`);
    }
  }

  for (const field of ["memberships", "courseSeedMemberships", "accessRequests"]) {
    if (persona[field] !== undefined && !Array.isArray(persona[field])) {
      throw new Error(`${field} must be an array for local auth persona ${persona.key}`);
    }
  }

  const courseSeedOfferingKeys = new Set();
  for (const membership of persona.courseSeedMemberships ?? []) {
    if (
      !membership ||
      typeof membership !== "object" ||
      typeof membership.offeringKey !== "string" ||
      !["instructor", "participant"].includes(membership.role)
    ) {
      throw new Error(`Invalid course seed membership for local auth persona ${persona.key}`);
    }
    if (courseSeedOfferingKeys.has(membership.offeringKey)) {
      throw new Error(`Duplicate course seed membership for local auth persona ${persona.key}`);
    }
    courseSeedOfferingKeys.add(membership.offeringKey);
  }
}

const personaPayload = JSON.stringify(personas, null, 2);
let fixtureTag = "ainigma_fixture";
let suffix = 0;
while (personaPayload.includes(`$${fixtureTag}$`)) {
  fixtureTag = `ainigma_fixture_${++suffix}`;
}

const fixtureMarker = "{{DEV_PERSONAS_JSON}}";

/** Render one seed template with the persona payload. */
function renderSeed(templatePath) {
  const template = read(templatePath);
  if (template.split(fixtureMarker).length !== 2) {
    throw new Error(`${templatePath} must contain exactly one ${fixtureMarker} marker.`);
  }
  return template
    .replaceAll("$ainigma_fixture$", `$${fixtureTag}$`)
    .replace(fixtureMarker, personaPayload);
}

const generatedSeed = (template) =>
  `-- @generated from supabase/seeds/${template} and supabase/dev-personas.json; do not edit manually.\n` +
  renderSeed(`../../../supabase/seeds/${template}`);
const seedChanged = [
  write("../../../supabase/tests/fixtures/core.sql", generatedSeed("core.template.sql")),
  write("../../../supabase/seeds/teaching.sql", generatedSeed("teaching.template.sql")),
].some(Boolean);

const personaTs = JSON.stringify(
  personas.map(({ key, label, description }) => ({ key, label, description })),
  null,
  2,
);
const recordsTs = JSON.stringify(
  Object.fromEntries(personas.map(({ key, email, userId }) => [key, { email, userId }])),
  null,
  2,
);
const personasChanged = write(
  "../src/dev/dev-local-auth.generated.ts",
  `// @generated from supabase/dev-personas.json — do not edit manually.\nexport const localAuthPersonas = ${personaTs} as const;\n\nexport type LocalAuthPersona = (typeof localAuthPersonas)[number]["key"];\nexport type LocalAuthPersonaOption = (typeof localAuthPersonas)[number];\nexport interface LocalAuthPersonaRecord { email: string; userId: string; }\n\nexport const localAuthPersonaRecords: Record<LocalAuthPersona, LocalAuthPersonaRecord> = ${recordsTs};\n`,
);

console.log(
  `${seedChanged || personasChanged ? "wrote" : "unchanged"} development auth fixtures from ${root}`,
);
