-- Test toolkit. A suite starts with `begin;` and `\ir fixtures/toolkit.sql`,
-- and ends with `select * from extensions.finish(); rollback;`.
--
-- Everything lives in the schema `t`, created inside the test transaction, so
-- it disappears with the rollback. The rules the helpers enforce:
--
--   * A statement runs as a named actor and the helper always returns to the
--     test owner, so no assertion can run under a leftover identity.
--   * Boundary assertions name who is allowed. Everyone else is checked too,
--     and must be denied: access is deny-by-default and added explicitly.
--   * Grant assertions state the exact set of grantees among all audited
--     roles, so an unexpected grant fails even for a role nobody thought of.
--   * Unknown actors, names and references raise instead of passing.
--
-- pgTAP resolves its own internals through the search path, so t.result, the
-- one function that emits a result, runs with `extensions` on it; every other
-- function uses an empty one.
create extension if not exists pgtap with schema extensions;
create schema t;
grant usage on schema t to public;
\ir modules.sql
\if :teaching_module
  -- The teaching project already loaded the development fixtures on reset.
\else
  \o /dev/null
  \ir core.sql
  \o
\endif
\ir world.sql
\ir names.sql
\ir actors.sql
\ir assertions.sql
\ir grants.sql
\ir setup.sql
\ir former_members.sql
