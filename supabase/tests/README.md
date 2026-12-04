# Database tests

Run `vp run supabase:test` against the local database. It runs, in order:

- `supabase:test:drift`: fails when `supabase/schemas` and the migrations
  differ. The CLI writes the difference as a migration; review it and apply it
  locally with `vp exec supabase migration up --local`.
- `supabase:permissions -- --check` fails when a module's generated permission defaults are stale.
- `supabase:sync-range -- --check` verifies the generated range roles.
- `supabase:test:contract`: `error-contract.mjs` checks that every database
  error a client branches on, listed in `error-contract.json`, is still raised
  with the SQLSTATE the client expects and still used by that client. When a
  client starts matching a database error, add it to that list.
- `supabase:test:plpgsql`: type-checks every application function body.
- `supabase:test:db`: `lint.mjs`, which rejects the patterns the toolkit
  replaces and names the helper to use, then every suite. Suites roll back.

Run one file with `vp exec supabase test db --local <test-file>`.

A suite's name starts with the schema module it tests: `core_` or `teaching_`.
Ainigma's database runs both. `vp run range:supabase:test` runs the shared `core_`
suites and the range project's own suites in `cyber-range/supabase/tests/`. Its schema check
verifies the range roles file and compares the shared core declarations with the range migrations.
The range boundary suite checks the core track registry and the absence of teaching
tables, the provisioning role and development course releases. On the range database the shared
test toolkit loads `fixtures/core.sql` inside each suite's transaction. The suite rolls back its
users, offerings and memberships when it finishes. Teaching loads the same fixture on local reset.

`fixtures/modules.sql` sets `teaching_module` from the database itself. A core
scenario that also checks a teaching reaction, such as a participant activity
event, guards that check with `\if :teaching_module`; a teaching-only scenario
is a `teaching_` suite and loads `fixtures/teaching.sql` for its helpers.

Four suites state the security contract as data, and are where a change to it
must be made:

- `core_21_database_security_invariants` scans the catalogs: RLS, role attributes
  and function hardening for every object.
- `core_25_grant_manifest` lists every privilege each audited role holds on the
  application's schemas, routines and tables. Anything more or less fails.
- `core_26_rpc_access_matrix` has a row for every public routine: its output
  columns, and either a call with the actors it must succeed for or the suites
  that cover it. A public routine without a row fails.
- `core_29_policy_manifest` lists every row-level security policy except the
  generated `<table>_function_access` rule, with its command, roles and
  conditions as the database prints them. It also fails when a policy names a
  role that lacks the privilege the policy's command needs, which marks it dead.

These manifests describe a whole database, so they run in both projects. Their
rows are grouped by module: core rows always, teaching rows inside
`\if :teaching_module`. A grant, routine or policy changes in the rows of the
module that owns the object.

Supabase grants `anon` and `authenticated` full table privileges on
`realtime.messages` and `storage.objects`, so their policies are the only
barrier. `teaching_28_realtime_boundary` and the download block of
`core_18_task_worker_delivery` run those policies as every actor, setting
`realtime.topic` and `storage.operation` the way Realtime and Storage do. These
two settings are the only ones the lint lets a suite pass to `set_config`.

`vp run supabase:test:mutation` checks that those suites notice regressions.
It grants each table and routine to a browser role and switches RLS off on
each table, one at a time and rolled back, and fails if a suite stays green.

Add a suite directly under `supabase/tests/`, named `<module>_<number>_<topic>.test.sql`:

```sql
begin;
\ir fixtures/toolkit.sql

select extensions.plan(2);

select t.executable_only_by(
  '{authenticated}', 'only authenticated callers can read their profile',
  'public.get_my_profile()'
);
select t.only(
  $$select * from public.list_offering_roster(t.offering('a'))$$,
  array['owner', 'instructor'],
  'only course staff can read the roster'
);

select * from extensions.finish();
rollback;
```

## Toolkit

`fixtures/toolkit.sql` creates the schema `t` inside the test transaction, so
it disappears with the rollback. It loads the world and then one file per
concern: names, actors, assertions, grants and setup. `core_16_toolkit.test.sql` proves each helper fails
when the boundary it guards is broken.

- **World.** `fixtures/world.sql` is the only place that names seeded courses,
  catalog fixtures, trusted platform roles and the SQLSTATEs that count as a
  denial. Suites refer to `t.offering('a')`, `t.offering_id('a')`,
  `t.profile('owner')` and `t.task_id('scoring-one')`. Seeded people are
  resolved by persona key from `dev-personas.json`, never copied.
- **Scenario values.** `t.remember(name, value)` writes a name once;
  `t.id(name)` and `t.ref(name)` read it and raise if it is missing.
  `t.replace` moves a name on purpose.
- **Actors.** Every statement names who runs it: a seeded persona, a person
  from `t.new_person(key)`, `anon`, `service_role`, a capability role, or a
  caller with extra JWT claims from `t.new_actor`. `t.is`, `t.returns`,
  `t.denied`, `t.lives` and the setup step `t.act` switch identity, run the
  statement and always return to the test owner. Suites never set a role or a
  JWT claim themselves.
- **Deny by default.** `t.only(sql, allow, description)` tries the statement as
  every actor in the world, rolled back each time. Listed actors must succeed.
  Every other actor must be refused with the SQLSTATE the world assigns to its
  kind: `PT404` for a known person, `PT401` for a JWT without a subject,
  `PT403` for a user without a profile, `42501` for a role without a grant.
  The world includes a revoked and a suspended participant of course A, so access
  that survives a revocation fails. An actor added later is denied until a
  suite allows it.
- **Exact grants.** Grants on application objects belong in
  `25_grant_manifest`, as one `t.role_can_only` profile per role. For objects
  outside the application schemas, `t.executable_only_by`,
  `t.schemas_used_only_by` and `t.readable_columns` state the complete set of
  grantees among every audited role.
- **Row visibility.** Use `t.visible_only(sql, allow, description)` when a
  policy filters rows instead of raising: listed actors must get at least one
  row, every other actor no rows or an error.
  `t.only_own(sql, column, owner_sql, description)` runs a listing as every
  person and checks each returned `column` value with `owner_sql`, which gets
  the value as `$1` and the caller's profile as `$2`. It fails when nobody got
  a row, so an empty listing cannot pass.
- **State checks.** `t.row_count(table, match, expected, description)` counts the
  rows whose columns equal the values in the `match` JSON object, read as the
  test owner. An empty match or an unknown column raises. Use it instead of a
  hand-written `count(*)`; joins and non-equality conditions still need SQL.
- **Setup.** `t.register_pepper()` and `t.publish_task(key)` publish a
  catalog fixture through the real capability RPCs and raise if a step fails.
  The `t.register_*_fixture` helpers run single steps as the calling actor.

Each helper is one pgTAP result, so `plan(n)` stays stable when the world
grows. Table existence and forced RLS are asserted once, for every table, in
`21_database_security_invariants`, which reads the catalogs directly and is the
one suite that does not load the toolkit.

Identifiers a scenario creates for itself, such as worker hosts, process
generations and Auth identity rows, are generated and named with
`t.remember(name, gen_random_uuid()::text)`; the lint rejects UUID literals.

## JavaScript harnesses

Two harnesses cover what a rolled-back transaction cannot. Both clone the local
database into a disposable one and never write to the development database.

- `vp run supabase:test:storage` runs real Storage and PostgREST containers and
  the Rust artifact builder against the clone, then grades the downloads.
- `vp run supabase:test:concurrency` drives separate, restricted database
  logins to check lock ordering and lease renewal across real connections.
  Run it with `SUPABASE_DB_CONTAINER=supabase_db_ainigma-range` to exercise the
  same core contract on range. The enrollment-mode check runs on Ainigma.
  It proves the lock order in `24_task_operations.sql`: participants in one
  course run in parallel, while one participant's work and course-wide changes
  wait for each other.
  Challenge admission, claim, renewal and close identify the relay by its
  database login, which a suite cannot change, so their ownership and deadline
  rules are tested here. Suite 18 covers the session-closing triggers, which do
  not depend on the login.

Both reuse `core_18_task_worker_delivery.test.sql` as committed setup, up to a
named marker comment in that suite (`-- STORAGE_E2E_BUILD_CLAIM_READY`,
`-- CONCURRENCY_INSTANCE_READY`). `harness.mjs` inlines `\ir` includes and
drops the toolkit schema before each commit. Keep those markers when editing
suite 18. The committing Week 4 setup lives in
`../test-fixtures/week4_artifact_builder_e2e.sql`, outside the CLI scan.
