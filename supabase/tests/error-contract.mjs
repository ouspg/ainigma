// Checks error-contract.json against the schema and the clients it names.
// Each entry must still be raised by the schema, with the client's SQLSTATE
// when the client checks one, and must still appear in the named client file,
// so the list can neither break silently nor go stale. A `recorded` entry is a
// code the client writes and the schema reads back; both must still contain it.
// Run: vp run supabase:test:contract. Static: no database is needed.
import { readFileSync, readdirSync } from "node:fs";
import { modules, projects, repository } from "../scripts/projects.mjs";

// The clients in error-contract.json all talk to Ainigma's database.
const schemaDirectories = projects.ainigma.modules.map(
  (module) => `${repository}${modules[module]}/`,
);
const contract = JSON.parse(
  readFileSync(new URL("./error-contract.json", import.meta.url), "utf8"),
);

// PL/pgSQL condition names the schema raises by name, as clients see them.
const conditionStates = new Map([
  ["no_data_found", "P0002"],
  ["invalid_parameter_value", "22023"],
  ["object_not_in_prerequisite_state", "55000"],
  ["insufficient_privilege", "42501"],
  ["check_violation", "23514"],
  ["null_value_not_allowed", "22004"],
  ["unique_violation", "23505"],
]);

/** SQL text without `--` comments, ignoring dashes inside quoted literals. */
function withoutComments(sql) {
  return sql
    .split("\n")
    .map((line) => {
      let quoted = false;
      for (let index = 0; index < line.length; index += 1) {
        if (line[index] === "'") quoted = !quoted;
        else if (!quoted && line.startsWith("--", index)) return line.slice(0, index);
      }
      return line;
    })
    .join("\n");
}

const sql = schemaDirectories
  .flatMap((directory) =>
    readdirSync(directory)
      .filter((name) => name.endsWith(".sql"))
      .sort()
      .map((name) => withoutComments(readFileSync(directory + name, "utf8"))),
  )
  .join("\n");

const problems = [];
const raised = new Map();
const raise = (message, state) =>
  raised.set(message, (raised.get(message) ?? new Set()).add(state));
for (const [, state, message] of sql.matchAll(
  /raise\s+sqlstate\s+'(\w{5})'\s+using\s+message\s*=\s*'([a-z0-9_]+)'/gi,
)) {
  raise(message, state);
}
for (const [, condition, message] of sql.matchAll(
  /raise\s+([a-z_]+)\s+using\s+message\s*=\s*'([a-z0-9_]+)'/gi,
)) {
  if (condition.toLowerCase() === "sqlstate") continue;
  const state = conditionStates.get(condition.toLowerCase());
  if (!state)
    problems.push(`the schema raises unmapped condition ${condition}; add its SQLSTATE here`);
  else raise(message, state);
}
for (const [, message] of sql.matchAll(/raise\s+exception\s+'([a-z0-9_]+)'/gi))
  raise(message, "P0001");

const seen = new Set();
const allowed = new Set(["client", "message", "sqlstate", "recorded"]);
for (const entry of contract.dependencies) {
  const label = `${entry.client}: ${entry.message}`;
  if (
    Object.keys(entry).some((key) => !allowed.has(key)) ||
    typeof entry.client !== "string" ||
    !/^[a-z0-9_]+$/.test(entry.message ?? "") ||
    (entry.sqlstate !== undefined && !/^[A-Z0-9]{5}$/.test(entry.sqlstate)) ||
    (entry.recorded !== undefined && (entry.recorded !== true || entry.sqlstate !== undefined))
  ) {
    problems.push(`${label}: malformed entry`);
    continue;
  }
  if (seen.has(label)) problems.push(`${label}: listed twice`);
  seen.add(label);

  let source;
  try {
    source = readFileSync(repository + entry.client, "utf8");
  } catch {
    problems.push(`${label}: the client file does not exist`);
    continue;
  }
  if (!source.includes(`"${entry.message}"`) && !source.includes(`'${entry.message}'`)) {
    problems.push(
      entry.recorded
        ? `${label}: the client no longer records this code, but the schema still reads it`
        : `${label}: the client no longer uses this code; remove the entry`,
    );
  }
  if (entry.sqlstate && !source.includes(`"${entry.sqlstate}"`)) {
    problems.push(`${label}: the client no longer checks ${entry.sqlstate}; update the entry`);
  }

  if (entry.recorded) {
    if (!sql.includes(`'${entry.message}'`)) {
      problems.push(`${label}: the schema no longer reads this recorded code`);
    }
    continue;
  }
  const states = raised.get(entry.message);
  if (!states) {
    problems.push(`${label}: the schema no longer raises this message`);
  } else if (entry.sqlstate && !states.has(entry.sqlstate)) {
    problems.push(
      `${label}: the schema raises it as ${[...states].join("/")}, but the client expects ${entry.sqlstate}`,
    );
  }
}

if (problems.length > 0) {
  console.error(
    `Database error contract broken:\n${problems.map((problem) => `  ${problem}`).join("\n")}`,
  );
  process.exit(1);
}
console.log(
  `Database error contract holds for ${contract.dependencies.length} client dependencies.`,
);
