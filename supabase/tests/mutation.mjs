// Run manually: vp run supabase:test:mutation
//
// Measures whether the security suites notice a regression. For every
// application table and routine it weakens one thing inside a transaction
// (a grant to a browser role, or row-level security switched off), runs the
// suite that must catch it, and rolls back. A mutation that leaves the suite
// green is a hole in the tests and fails this command. Nothing is committed.
import { psqlAsync as psql, sqlWithIncludes } from "./harness.mjs";

// Each row is `suite<TAB>statement`: the weakening and the suite that owns
// the invariant it breaks. Objects come from the catalogs, so new tables and
// routines are mutated as soon as they exist.
const mutations = (
  await psql(`
    with relation as (
      select format('%I.%I', namespace.nspname, class.relname) as name, class.oid
      from pg_class as class
      join pg_namespace as namespace on namespace.oid = class.relnamespace
      where namespace.nspname in ('public', 'private') and class.relkind in ('r', 'p')
    )
    select 'grants' || E'\\t' || format('grant %s on %s to %s', privilege.name, relation.name, privilege.role)
    from relation
    cross join (values ('select', 'authenticated'), ('insert', 'anon'), ('delete', 'service_role'))
      as privilege(name, role)
    where not has_table_privilege(privilege.role, relation.oid, privilege.name)
    union all
    select 'grants' || E'\\t' || format('grant execute on function %s to anon', routine.oid::regprocedure)
    from pg_proc as routine
    where routine.pronamespace in ('public'::regnamespace, 'private'::regnamespace)
      and not has_function_privilege('anon', routine.oid, 'execute')
    union all
    select 'invariants' || E'\\t' || format('alter table %s %s row level security', relation.name, change.action)
    from relation cross join (values ('disable'), ('no force')) as change(action)
  `)
)
  .split("\n")
  .filter(Boolean)
  .map((line) => line.split("\t"));

const suites = {
  grants: sqlWithIncludes("./core_25_grant_manifest.test.sql"),
  invariants: sqlWithIncludes("./core_21_database_security_invariants.test.sql"),
};
for (const [name, sql] of Object.entries(suites)) {
  if (!sql.startsWith("begin;")) throw new Error(`${name} suite must start with begin;`);
  if ((await psql(sql)).includes("not ok")) throw new Error(`${name} suite must pass unmutated`);
}

// Mutations run in parallel. Two that touch related catalog rows can collide
// and abort; those are repeated one at a time, so an abort is never mistaken
// for a detection or for a miss.
const survivors = [];
async function attempt([suite, statement], collided) {
  try {
    const output = await psql(suites[suite].replace("begin;", `begin;\n${statement};`));
    if (!output.includes("not ok")) survivors.push(statement);
  } catch (error) {
    if (!collided) throw error;
    collided.push([suite, statement]);
  }
}
const queue = [...mutations];
const collided = [];
await Promise.all(
  Array.from({ length: 8 }, async () => {
    for (let next = queue.shift(); next; next = queue.shift()) await attempt(next, collided);
  }),
);
for (const mutation of collided) await attempt(mutation);

console.log(`${mutations.length - survivors.length} of ${mutations.length} mutations detected`);
if (survivors.length > 0) {
  console.error(
    `Undetected:\n${survivors.sort((left, right) => left.localeCompare(right)).join("\n")}`,
  );
  process.exit(1);
}
