-- Disposable durability test fixture for the external access worker.
--
-- This fixture seeds the database state that the ignored durability tests
-- need. `platform.json` is the single source of the test data: it holds one
-- object for each offering with the provider metadata and the scenarios. This
-- file reads that object and creates the rows. Do not put fixture values in
-- this file or in the Rust tests.
--
-- Prerequisites:
--   1. Reset the local database (npx --no-install supabase db reset --local --yes).
--   2. Run this file with psql from the repository root. The Supabase CLI
--      cannot run the `\set` command with `cat` in this file.
--
-- The fixture is not idempotent. It cannot restore rows that a test changed.
-- Reset the database before each full test run.
--
-- JSON offering object:
--   provider_kind      the provider kind (for example 'fake')
--   provider_issuer    optional, default from `__defaults__`
--   group_id           the stable member group ID
--   group_handle       the member group handle (for example the GitHub org)
--   email_domain       optional, default from `__defaults__`
--   template_owner     optional, default from `__defaults__`
--   template_name      optional, default from `__defaults__`
--   repository_jobs    optional, default false. When true, the fixture queues
--                      one repository job for each scenario.
--   scenarios          the approved access rows. Each scenario has:
--                        scenario                  the scenario number
--                        target                    the invitation target email
--                        method                    optional, default
--                                                  'external_user_id'
--                        state                     the starting access state
--                        external_user_id          optional stable ID
--                        provider_user_handle      optional provider handle
--                        external_invitation_id   optional recorded invitation
--
-- The `__defaults__` object holds the values that the offerings share. An
-- offering can override each default. It also holds the fixture owner:
--   owner_email        the owner account email
--   owner_auth_user_id the owner auth user ID (the approver of the requests)
--
-- Examples:
--   'fake-durability-test'    the main offering with the scenarios 1 to 22
--   'fake-durability-orch-N'  one offering for each webhook orchestration test
--   'fake-durability-multi-N' two offerings for one student (one group)
--
-- The fixture derives the definition key (offering key + '-definition'), the
-- release, and the offering code from the offering key.
--
-- After you apply this fixture, run the ignored tests one at a time:
--   DATABASE_URL='postgresql://postgres:postgres@127.0.0.1:54322/postgres' \
--     cargo test -p ainigma-external-access-worker -- --ignored --test-threads=1

\set ON_ERROR_STOP on
\set fixture_json `cat crates/ainigma-external-access-worker/src/tests/fixtures/platform.json`

create temporary table fake_scenarios as
select
  offering.key as offering_key,
  offering.value->>'provider_kind' as provider_kind,
  coalesce(offering.value->>'provider_issuer',
           defaults.value->>'provider_issuer') as provider_issuer,
  offering.value->>'group_id' as group_id,
  offering.value->>'group_handle' as group_handle,
  coalesce(offering.value->>'email_domain',
           defaults.value->>'email_domain') as email_domain,
  coalesce(offering.value->>'template_owner',
           defaults.value->>'template_owner') as template_owner,
  coalesce(offering.value->>'template_name',
           defaults.value->>'template_name') as template_name,
  coalesce((offering.value->>'repository_jobs')::boolean, false) as repository_jobs,
  (row->>'scenario')::smallint as number,
  row->>'target' as email,
  coalesce(row->>'method', 'external_user_id') as method,
  row->>'state' as state,
  row->>'external_user_id' as external_user_id,
  coalesce(row->>'external_user_handle', row->>'provider_user_handle') as external_user_handle,
  row->>'external_invitation_id' as external_invitation_id
from jsonb_each(:'fixture_json'::jsonb) as offering(key, value)
cross join (select :'fixture_json'::jsonb->'__defaults__' as value) as defaults
cross join lateral jsonb_array_elements(offering.value->'scenarios') as entries(row)
where offering.value ? 'scenarios';

create temporary table fake_defaults as
select
  defaults.value->>'owner_email' as owner_email,
  (defaults.value->>'owner_auth_user_id')::uuid as owner_auth_user_id
from (select :'fixture_json'::jsonb->'__defaults__' as value) as defaults;

do $fixture$
declare
  v_offering record;
  v_release_id uuid;
begin

insert into auth.users (
  instance_id, id, aud, role, email,
  confirmation_token, recovery_token,
  email_change_token_current, email_change_token_new, email_change,
  phone_change_token, phone_change, reauthentication_token,
  raw_app_meta_data, raw_user_meta_data, created_at, updated_at
) values (
  '00000000-0000-0000-0000-000000000000'::uuid,
  (select owner_auth_user_id from fake_defaults),
  'authenticated', 'authenticated', (select owner_email from fake_defaults),
  '', '', '', '', '', '', '', '',
  '{"provider":"email","providers":["email"]}'::jsonb,
  '{}'::jsonb,
  clock_timestamp(), clock_timestamp()
) on conflict (id) do nothing;

perform private.ensure_auth_user_profile((select owner_auth_user_id from fake_defaults));

create temporary table fake_owner on commit drop as
select link.profile_id
from private.auth_user_links as link
where link.auth_user_id = (select owner_auth_user_id from fake_defaults);

-- One definition, release, and published offering for each JSON offering.
for v_offering in
  select offering_key, provider_kind, provider_issuer, group_id, group_handle,
         email_domain, template_owner, template_name
  from fake_scenarios
  group by offering_key, provider_kind, provider_issuer, group_id, group_handle,
           email_domain, template_owner, template_name
  order by offering_key
loop
  insert into private.tracks (track_key)
  values (v_offering.offering_key || '-definition');

  insert into private.track_external_groups (
    track_key,
    provider_kind,
    provider_issuer,
    external_group_id,
    external_group_handle,
    repository_template_owner,
    repository_template_name,
    email_domain_enforced
  ) values (
    v_offering.offering_key || '-definition',
    v_offering.provider_kind,
    v_offering.provider_issuer,
    v_offering.group_id,
    v_offering.group_handle,
    v_offering.template_owner,
    v_offering.template_name,
    true
  ) on conflict (track_key) do nothing;

  insert into private.track_external_email_domains (
    track_key, domain_suffix
  ) values (
    v_offering.offering_key || '-definition', v_offering.email_domain
  ) on conflict (track_key, domain_suffix) do nothing;

  v_release_id := private.register_track_release(
    v_offering.offering_key || '-definition',
    left(encode(extensions.digest(v_offering.offering_key, 'sha256'), 'hex'), 40),
    encode(extensions.digest(v_offering.offering_key || ':digest', 'sha256'), 'hex'),
    v_offering.offering_key
  );

  perform private.branch_offering(
    v_offering.offering_key,
    v_release_id,
    'F' || upper(substr(encode(extensions.digest(v_offering.offering_key, 'sha256'), 'hex'), 1, 8)),
    (select profile_id from fake_owner)
  );

  update public.offerings
  set status = 'published'
  where offering_key = v_offering.offering_key;
end loop;

create temporary table fake_student_auth on commit drop as
select distinct
  substr(encode(extensions.digest(s.email, 'sha256'), 'hex'), 1, 32)::uuid as auth_user_id,
  s.email
from fake_scenarios as s;

insert into auth.users (
  instance_id, id, aud, role, email,
  confirmation_token, recovery_token,
  email_change_token_current, email_change_token_new, email_change,
  phone_change_token, phone_change, reauthentication_token,
  raw_app_meta_data, raw_user_meta_data, created_at, updated_at
)
select
  '00000000-0000-0000-0000-000000000000'::uuid,
  auth.auth_user_id::uuid,
  'authenticated',
  'authenticated',
  auth.email,
  '', '', '', '', '', '', '', '',
  '{"provider":"email","providers":["email"]}'::jsonb,
  '{}'::jsonb,
  clock_timestamp(),
  clock_timestamp()
from fake_student_auth as auth
on conflict (id) do nothing;

perform private.ensure_auth_user_profile(auth.auth_user_id::uuid)
from fake_student_auth as auth;

-- Approved access requests for every scenario.
insert into private.offering_access_requests (
  offering_id, requester_profile_id, requested_role, reason,
  status, decision_source, decided_at, decided_by
)
select
  offering.id,
  link.profile_id,
  'participant',
  'fake platform durability test',
  'approved',
  'owner',
  clock_timestamp(),
  owner.profile_id
from fake_scenarios as s
join public.offerings as offering on offering.offering_key = s.offering_key
join private.auth_user_links as link on link.auth_user_id = substr(encode(extensions.digest(s.email, 'sha256'), 'hex'), 1, 32)::uuid
cross join fake_owner as owner
where not exists (
  select 1
  from private.offering_access_requests as existing
  where existing.offering_id = offering.id
    and existing.requester_profile_id = link.profile_id
);

-- External access records in their starting states. A not_started record has
-- no group values yet, because the database constraint requires null group
-- values before the invitation workflow starts.
insert into private.external_offering_access (
  offering_id, profile_id, access_request_id,
  external_group_id, external_group_handle,
  external_user_id, external_user_handle,
  external_invitation_id, invitation_method, invitation_target,
  state, invited_at, accepted_at, failure_code, last_checked_at
)
select
  offering.id,
  link.profile_id,
  request.id,
  case when s.state = 'not_started' then null else s.group_id end,
  case when s.state = 'not_started' then null else s.group_handle end,
  s.external_user_id,
  s.external_user_handle,
  s.external_invitation_id,
  s.method::private.external_invitation_method,
  s.email,
  s.state::private.external_offering_access_state,
  -- Each state carries the evidence the database requires of it.
  case when s.external_invitation_id is not null
    or s.state in ('invitation_pending', 'sso_required') then clock_timestamp() end,
  case when s.state = 'active' then clock_timestamp() end,
  case when s.state = 'failed' then 'fixture_failure' end,
  clock_timestamp()
from fake_scenarios as s
join public.offerings as offering on offering.offering_key = s.offering_key
join private.auth_user_links as link on link.auth_user_id = substr(encode(extensions.digest(s.email, 'sha256'), 'hex'), 1, 32)::uuid
join private.offering_access_requests as request
  on request.offering_id = offering.id
 and request.requester_profile_id = link.profile_id
 and request.status = 'approved'
on conflict (offering_id, profile_id) do nothing;

-- Verified stable identities. The confirmation RPC requires the identifier
-- before it can bind the handle. A profile can have one active external ID
-- per issuer, so the same student in two offerings gets one row.
insert into private.profile_identifiers (
  profile_id, kind, issuer, scheme_version, normalized_value,
  verified_at, last_verified_at
)
select distinct on (link.profile_id, s.external_user_id)
  link.profile_id,
  'external_user_id',
  s.provider_issuer,
  1,
  s.external_user_id,
  clock_timestamp(),
  clock_timestamp()
from fake_scenarios as s
join private.auth_user_links as link on link.auth_user_id = substr(encode(extensions.digest(s.email, 'sha256'), 'hex'), 1, 32)::uuid
where s.external_user_id is not null
  and not exists (
    select 1
    from private.profile_identifiers as existing
    where existing.profile_id = link.profile_id
      and existing.kind = 'external_user_id'
      and existing.issuer = s.provider_issuer
      and existing.normalized_value = s.external_user_id
      and existing.revoked_at is null
  );

-- Active participant memberships for the already-active scenarios.
insert into public.offering_memberships (
  offering_id, profile_id, role, status, created_from_access_request_id
)
select
  offering.id,
  link.profile_id,
  'participant',
  'active',
  request.id
from fake_scenarios as s
join public.offerings as offering on offering.offering_key = s.offering_key
join private.auth_user_links as link on link.auth_user_id = substr(encode(extensions.digest(s.email, 'sha256'), 'hex'), 1, 32)::uuid
join private.offering_access_requests as request
  on request.offering_id = offering.id
 and request.requester_profile_id = link.profile_id
 and request.status = 'approved'
where s.state = 'active'
on conflict (offering_id, profile_id) do nothing;

-- Durable repository jobs for the offerings that request them, queued before
-- access is active. The worker cannot claim them until the access record is
-- active.
insert into private.offering_repository_provisioning (
  offering_id, profile_id, track_key, access_request_id,
  external_group_id, external_group_handle,
  repository_template_owner, repository_template_name
)
select
  offering.id,
  link.profile_id,
  offering.track_key,
  request.id,
  s.group_id,
  s.group_handle,
  s.template_owner,
  s.template_name
from fake_scenarios as s
join public.offerings as offering on offering.offering_key = s.offering_key
join private.auth_user_links as link on link.auth_user_id = substr(encode(extensions.digest(s.email, 'sha256'), 'hex'), 1, 32)::uuid
join private.offering_access_requests as request
  on request.offering_id = offering.id
 and request.requester_profile_id = link.profile_id
 and request.status = 'approved'
where s.repository_jobs
on conflict (offering_id, profile_id) do nothing;

end
$fixture$;
