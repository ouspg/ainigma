-- The test world: the one place where suites name who and what exists.
--
-- It only declares names. People and offerings are resolved from the seeded
-- development data by key, never copied, and application rows are created
-- through the real RPCs by the setup helpers in toolkit.sql. Loaded by
-- toolkit.sql after it creates the transaction-local schema `t`.

-- Seeded offerings by short name. `t.offering(name)` is the route key the public
-- API takes; `t.offering_id(name)` is the row identity.
create table t.offerings (
  name text primary key,
  definition_key text not null,
  offering_key text not null
);
insert into t.offerings values
  ('a', 'test-course-a', 'test-course-a-local'),
  ('b', 'test-course-b', 'test-course-b-local');

-- Valid catalog inputs for the assignment suites. Rows exist only here until a
-- suite publishes one through the publisher RPCs; malformed inputs and
-- expected results stay in the suite that exercises them.
create table t.assignment_fixtures (
  assignment_key private.assignment_key primary key,
  offering text not null default 'a' references t.offerings,
  assignment_version private.assignment_semver not null default '1.0.0',
  backend private.assignment_backend not null,
  points_numerator private.exact_fraction_numerator not null,
  points_denominator private.exact_fraction_denominator not null default 1,
  required_capabilities private.assignment_capability[] not null default '{}',
  required_labels jsonb not null default '{}',
  content_digest text,
  group_key private.assignment_group_key not null,
  -- Preserve the transport string exactly, including its UTC representation.
  submission_deadline text not null default '2099-01-01T00:00:00Z'
);

insert into t.assignment_fixtures (
  assignment_key, backend, points_numerator, group_key
) values
  ('static-one', 'static', 10, 'week-1'),
  ('scoring-one', 'static', 7, 'scoring-week'),
  ('staff-review-one', 'static', 5, 'staff-review-week'),
  ('retention-one', 'static', 3, 'retention-week');

insert into t.assignment_fixtures (
  assignment_key, backend, points_numerator, required_capabilities, group_key
) values
  ('artifact-one', 'artifact', 5, '{artifact:build}', 'week-1'),
  ('instance-one', 'instance', 5, '{instance:provision}', 'week-1');

insert into t.assignment_fixtures (
  assignment_key, backend, points_numerator, group_key, submission_deadline
) values
  ('expired-one', 'static', 1, 'week-2', '2000-01-01T00:00:00Z');

insert into t.assignment_fixtures (assignment_key, backend, points_numerator, group_key) values
  ('delivery-instance', 'instance', 5, 'delivery'),
  ('delivery-static', 'static', 5, 'delivery'),
  ('delivery-other', 'static', 0, 'delivery'),
  ('delivery-other-instance', 'instance', 0, 'delivery'),
  ('delivery-download', 'artifact', 0, 'delivery'),
  ('ingress-contract', 'instance', 1, 'ingress'),
  ('manual-review-one', 'static', 10, 'manual-week');

-- Offering B copies, for attacks that cross from one offering to another.
insert into t.assignment_fixtures (assignment_key, offering, backend, points_numerator, group_key) values
  ('scoring-b', 'b', 'static', 7, 'scoring-week-b'),
  ('manual-review-b', 'b', 'static', 10, 'manual-week-b');

insert into t.assignment_fixtures (
  assignment_key, assignment_version, backend, points_numerator,
  required_capabilities, required_labels, group_key
) values
  ('builder-artifact-one', '1.2.3+build-7', 'artifact', 5, '{artifact:build}', '{"os":"linux"}', 'week-1'),
  ('builder-instance-one', '1.2.3', 'instance', 5, '{artifact:build}', '{"os":"linux"}', 'week-1');

create table t.subpart_fixtures (
  assignment_key private.assignment_key not null references t.assignment_fixtures,
  subpart_key private.assignment_subpart_key not null,
  subpart_type private.assignment_subpart_type not null,
  weight private.assignment_weight not null,
  is_required boolean not null,
  normalizer private.assignment_normalizer,
  verifier_kind private.assignment_verifier_kind,
  max_answer_bytes private.assignment_answer_byte_limit,
  scoring_mode private.assignment_scoring_mode not null default 'automatic',
  allow_generated_answer_reuse boolean not null default false,
  shared_answer text,
  primary key (assignment_key, subpart_key)
);

insert into t.subpart_fixtures (
  assignment_key, subpart_key, subpart_type, weight, is_required,
  normalizer, verifier_kind, max_answer_bytes, shared_answer
) values
  ('static-one', 'bookmark', 'bookmark', 0, true, null, null, null, null),
  ('static-one', 'answer', 'generated_answer', 10, true, 'exact-v1', 'shared', 128, null),
  ('artifact-one', 'answer', 'generated_answer', 5, true, 'trim-v1', 'generated', 128, null),
  ('instance-one', 'answer', 'generated_answer', 5, true, 'exact-v1', 'generated', 128, null),
  ('expired-one', 'answer', 'generated_answer', 1, true, 'exact-v1', 'shared', 128, null),
  ('scoring-one', 'required', 'generated_answer', 5, true, 'trim-v1', 'shared', 128, 'letmein'),
  ('scoring-one', 'zero', 'shared_answer', 0, true, 'exact-v1', 'shared', 128, 'zero-answer'),
  ('scoring-one', 'optional', 'generated_answer', 2, false, 'trim-v1', 'shared', 128, 'optional-answer'),
  ('scoring-one', 'bookmark', 'bookmark', 0, false, null, null, null, null),
  ('staff-review-one', 'answer', 'generated_answer', 5, true, 'trim-v1', 'shared', 128, 'letmein'),
  ('retention-one', 'answer', 'generated_answer', 3, true, 'exact-v1', 'shared', 128, 'keep-me'),
  ('scoring-b', 'required', 'generated_answer', 7, true, 'trim-v1', 'shared', 128, 'letmein'),
  ('builder-artifact-one', 'answer', 'generated_answer', 5, true, 'trim-v1', 'generated', 128, null),
  ('builder-instance-one', 'answer', 'generated_answer', 5, true, 'exact-v1', 'generated', 128, null),
  ('delivery-instance', 'answer', 'generated_answer', 5, true, 'trim-v1', 'generated', 128, null),
  ('delivery-static', 'answer', 'generated_answer', 5, true, 'trim-v1', 'shared', 128, 'right'),
  ('ingress-contract', 'answer', 'generated_answer', 1, true, 'trim-v1', 'generated', 128, null);

insert into t.subpart_fixtures (
  assignment_key, subpart_key, subpart_type, weight, is_required,
  normalizer, verifier_kind, max_answer_bytes, scoring_mode
) values
  ('manual-review-one', 'answer', 'generated_answer', 10, true, null, null, 4096, 'manual'),
  ('manual-review-b', 'answer', 'generated_answer', 10, true, null, null, 4096, 'manual');

insert into t.subpart_fixtures (
  assignment_key, subpart_key, subpart_type, weight, is_required,
  normalizer, verifier_kind, max_answer_bytes, allow_generated_answer_reuse
) values
  ('builder-artifact-one', 'indicator', 'generated_answer', 0, false, 'exact-v1', 'generated', 128, true);

-- Input data only: reading it confers no authority on application tables.
grant select on t.assignment_fixtures, t.subpart_fixtures to ainigma_publisher;

-- Schemas whose tables and routines are the application's own. Grant audits
-- enumerate these from the catalogs, so new objects are covered when added.
create table t.application_schemas (schema_name regnamespace primary key);
insert into t.application_schemas values ('public'), ('private');

-- Roles outside the grant audit, each with the reason it is trusted. Every
-- other role in the cluster is audited, including ones added later.
create table t.platform_roles (
  role_name regrole primary key,
  reason text not null
);
insert into t.platform_roles values
  ('postgres', 'bootstrap owner; a member of every capability role'),
  ('supabase_admin', 'platform superuser'),
  ('ainigma_function_owner', 'owns the application routines'),
  ('supabase_etl_admin', 'platform replication reader through pg_read_all_data'),
  ('supabase_read_only_user', 'platform reader through pg_read_all_data');

-- People a suite creates for itself with t.new_person, by key.
create table t.people (key text primary key, user_id uuid not null unique);

-- Callers a suite defines for itself with t.new_actor: a role plus the extra
-- JWT claims a signed token for it would carry.
create table t.claim_actors (
  key text primary key,
  role_name regrole not null,
  claims jsonb not null
);

-- Everyone a boundary assertion acts as, and the SQLSTATE the application
-- must refuse each kind of caller with. Personas come from the seed or from
-- t.new_person; `anon` and `service_role` are the remaining Data API roles;
-- every capability role is discovered, so a new one is denied everywhere until
-- a suite allows it. The malformed actors are authenticated requests that
-- must never be served: a JWT without a subject, and one whose user is absent.
-- Platform roles can be acted as for setup, but boundary assertions skip them.
--
--   PT404  a known person without access; it also hides whether the thing exists
--   PT401  no authenticated subject
--   PT403  a subject without a provisioned profile
--   42501  a role that holds no grant
create view t.actors as
select actor.key, actor.kind, case
    when actor.kind = 'persona' then 'PT404'
    when actor.key = 'authenticated_without_subject' then 'PT401'
    when actor.key = 'unprovisioned_user' then 'PT403'
    else '42501'
  end as denied_with
from (
  select person.key, 'persona'::text as kind from t.people as person
  union all
  select claim_actor.key, 'claims' from t.claim_actors as claim_actor
  union all
  select malformed.key, 'malformed'
  from (values ('authenticated_without_subject'), ('unprovisioned_user')) as malformed(key)
  union all
  select pg_catalog.substr(identity_row.identity_data ->> 'user_name', 15), 'persona'
  from auth.identities as identity_row
  where identity_row.provider = 'github'
    and identity_row.identity_data ->> 'user_name' like 'ainigma-local-%'
  union all
  select api_role.key, 'api_role' from (values ('anon'), ('service_role')) as api_role(key)
  union all
  select role_row.rolname::text, 'capability_role'
  from pg_catalog.pg_roles as role_row
  where role_row.rolname like 'ainigma\_%' escape '\'
    and role_row.oid not in (select platform.role_name from t.platform_roles as platform)
  union all
  select platform.role_name::text, 'platform_role' from t.platform_roles as platform
) as actor;
