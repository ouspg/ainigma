// Keeps the SQL suites on the toolkit. Run by `vp run supabase:test:db` before
// the suites; a violation names the helper to use instead.
import { readdirSync, readFileSync } from "node:fs";
import { fileURLToPath } from "node:url";
import { modules } from "../scripts/projects.mjs";

const directory = fileURLToPath(new URL(".", import.meta.url));

// The catalog-wide invariants read privileges and RLS flags straight from the
// catalogs by design, and load no fixtures.
const catalogInvariants = "core_21_database_security_invariants.test.sql";
// The toolkit's own test inspects the request context the helpers set.
const toolkitTest = "core_16_toolkit.test.sql";
// The policy manifest reads the catalogs to find policies no role can use.
const policyManifest = "core_29_policy_manifest.test.sql";

const rules = [
  {
    pattern: /insert\s+into\s+auth\.users/i,
    use: "t.new_person(key) so the user becomes an actor with a generated identity",
  },
  {
    pattern: /^\s*(set\s+(local\s+)?role\b|reset\s+role\b)/im,
    use: "an actor helper (t.returns, t.is, t.denied, t.lives, t.act); suites never switch role",
  },
  {
    // The platform request settings Realtime and Storage set are allowed.
    pattern: /\bset_config\s*\((?!\s*'(realtime\.topic|storage\.operation)')/i,
    use: "t.remember(name, value) and t.id(name) / t.ref(name)",
  },
  {
    pattern: /request\.jwt/i,
    use: "an actor helper, or t.new_actor for a caller with extra claims",
    except: [toolkitTest],
  },
  {
    pattern: /\bhas_(function|table|column|any_column|schema)_privilege\s*\(/i,
    use: "an exact grant helper (t.executable_only_by, t.tables_grant_only, t.role_can_only, ...)",
    except: [catalogInvariants, policyManifest],
  },
  {
    pattern: /\b(relrowsecurity|relforcerowsecurity)\b|extensions\.has_table\s*\(/i,
    use: "nothing: 21_database_security_invariants covers every table",
    except: [catalogInvariants],
  },
  {
    pattern: /\b(grant|revoke)\s+ainigma_\w+(\s*,\s*ainigma_\w+)*\s+(to|from)\s+postgres\b/i,
    use: "an actor helper; it assumes the role without granting the test owner its privileges",
  },
  {
    pattern: /pg_temp\.test_/i,
    use: "the toolkit's t.* helpers",
  },
  {
    pattern: /'[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}'/i,
    use: "a generated, named identifier: t.remember(name, gen_random_uuid()::text) and t.id(name)",
  },
  {
    pattern: /(?<!')'test-course-[ab](-local|-test-course-[ab]-local)?'(?!')/,
    use: "t.offering_row(name), t.offering(name) or t.offering_id(name) from the test world",
  },
];

// A suite's name starts with the schema module it tests. Every project runs the
// core suites; Ainigma's also runs the teaching ones. The suites share one
// folder because the test runner mounts only the folder of the files it runs.
const suiteModules = Object.keys(modules);

const violations = [];
for (const file of readdirSync(directory)
  .filter((name) => name.endsWith(".test.sql"))
  .sort()) {
  if (!suiteModules.some((module) => file.startsWith(`${module}_`))) {
    violations.push(`${file}: name does not start with a module (${suiteModules.join(", ")})`);
  }
  const lines = readFileSync(`${directory}/${file}`, "utf8").split("\n");
  if (file !== catalogInvariants && !lines.includes("\\ir fixtures/toolkit.sql")) {
    violations.push(`${file}: does not load fixtures/toolkit.sql`);
  }
  lines.forEach((line, index) => {
    for (const rule of rules) {
      if (rule.except?.includes(file) || !rule.pattern.test(line)) continue;
      violations.push(`${file}:${index + 1}: ${line.trim().slice(0, 80)}\n    use ${rule.use}`);
    }
  });
}

if (violations.length > 0) {
  console.error(`Supabase test lint failed:\n${violations.join("\n")}`);
  process.exit(1);
}
