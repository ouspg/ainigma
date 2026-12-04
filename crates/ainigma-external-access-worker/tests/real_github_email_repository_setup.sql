-- Disposable real-provider test fixture.
--
-- This seeds the production course-access and repository-provisioning tables.
-- It does not create GitHub members or repositories; those are created by the
-- worker and remain in GitHub when this database is reset.
--
-- Required psql variables:
--   test_offering_key
--   test_organization_id
--   test_organization_handle
--   test_template_owner
--   test_template_repository
--   test_email_domain
--   test_owner_auth_user_id
--   test_emails (newline-separated email addresses)
--
\if :{?test_offering_key}
\else
  \set test_offering_key test-course-a-local
\endif
\if :{?test_organization_id}
\else
  \echo 'test_organization_id is required'
  \quit 3
\endif
\if :{?test_organization_handle}
\else
  \echo 'test_organization_handle is required'
  \quit 3
\endif
\if :{?test_template_owner}
\else
  \echo 'test_template_owner is required'
  \quit 3
\endif
\if :{?test_template_repository}
\else
  \echo 'test_template_repository is required'
  \quit 3
\endif
\if :{?test_email_domain}
\else
  \echo 'test_email_domain is required'
  \quit 3
\endif
\if :{?test_owner_auth_user_id}
\else
  \echo 'test_owner_auth_user_id is required'
  \quit 3
\endif
\if :{?test_emails}
\else
  \set test_emails 'student-01@example.edu'
\endif

select count(*) > 0 as test_offering_exists
from public.offerings
where offering_key = :'test_offering_key'
\gset
select 'email-test-' || substr(encode(extensions.digest(:'test_offering_key', 'sha256'), 'hex'), 1, 16)
  as test_track_key
\gset

select count(*) > 0 as test_owner_exists
from private.auth_user_links
where auth_user_id = :'test_owner_auth_user_id'::uuid
\gset
\if :test_owner_exists
\else
  \echo 'the selected owner Auth user does not have a profile'
  \quit 3
\endif

begin;

\if :test_offering_exists
\else
  -- Create a disposable definition/release/offering when the clean database
  -- does not contain the configured offering yet.
  insert into private.tracks (track_key)
  values (:'test_track_key');

  insert into private.track_external_groups (
    track_key,
    provider_kind,
    provider_issuer,
    external_group_id,
    external_group_handle,
    repository_template_owner,
    repository_template_name
  )
  values (
    :'test_track_key',
    'github',
    'github',
    :'test_organization_id',
    :'test_organization_handle',
    :'test_template_owner',
    :'test_template_repository'
  )
  on conflict (track_key) do nothing;

  select private.register_track_release(
    :'test_track_key',
    repeat('0', 40),
    repeat('0', 64),
    'real-github-email-test'
  ) as test_release_id
  \gset

  select private.branch_offering(
    :'test_offering_key',
    :'test_release_id'::uuid,
    'EMAIL-' || upper(substr(encode(extensions.digest(:'test_offering_key', 'sha256'), 'hex'), 1, 12)),
    (
      select link.profile_id
      from private.auth_user_links as link
      where link.auth_user_id = :'test_owner_auth_user_id'::uuid
    )
  );
\endif

update public.offerings
set status = 'published'
where offering_key = :'test_offering_key';

-- The track is shared by the selected offering. Run this only on
-- a disposable/test offering or use a dedicated test track.
update private.track_external_groups as organization
set external_group_id = :'test_organization_id',
    external_group_handle = :'test_organization_handle',
    repository_template_owner = :'test_template_owner',
    repository_template_name = :'test_template_repository',
    email_domain_enforced = true
from public.offerings as offering
where offering.track_key = organization.track_key
  and offering.offering_key = :'test_offering_key';

delete from private.track_external_email_domains as domain
where domain.track_key = (
  select offering.track_key
  from public.offerings as offering
  where offering.offering_key = :'test_offering_key'
);

insert into private.track_external_email_domains (
  track_key,
  domain_suffix
)
select offering.track_key, lower(:'test_email_domain')
from public.offerings as offering
where offering.offering_key = :'test_offering_key'
on conflict (track_key, domain_suffix) do nothing;

create temporary table email_batch (
  email text primary key
) on commit drop;

select count(*) > 0 as invalid_test_email
from regexp_split_to_table(
  replace(:'test_emails', E'\\n', E'\n'),
  E'\\r?\\n'
) as email
where btrim(email) <> ''
  and (
    btrim(email) !~ '^[^[:space:]@]+@[^[:space:]@]+$'
    or not (
      split_part(lower(btrim(email)), '@', 2) = lower(:'test_email_domain')
      or split_part(lower(btrim(email)), '@', 2) like '%.' || lower(:'test_email_domain')
    )
  )
\gset
\if :invalid_test_email
  \echo 'test_emails contains an invalid address or an address outside test_email_domain'
  do $$
  begin
    raise exception 'invalid test email address';
  end
  $$;
\endif

insert into email_batch (email)
select lower(btrim(email))
from regexp_split_to_table(
  replace(:'test_emails', E'\\n', E'\n'),
  E'\\r?\\n'
) as email
where btrim(email) <> ''
  and (
    split_part(lower(btrim(email)), '@', 2) = lower(:'test_email_domain')
    or split_part(lower(btrim(email)), '@', 2) like '%.' || lower(:'test_email_domain')
  )
on conflict do nothing;

select count(*) > 0 as test_email_exists
from email_batch
\gset
\if :test_email_exists
\else
  \echo 'test_emails did not contain any addresses in test_email_domain'
  do $$
  begin
    raise exception 'test email batch is empty';
  end
  $$;
\endif

-- Auth provisioning creates one application profile per email account.
insert into auth.users (
  instance_id,
  id,
  aud,
  role,
  email,
  confirmation_token,
  recovery_token,
  email_change_token_current,
  email_change_token_new,
  email_change,
  phone_change_token,
  phone_change,
  reauthentication_token,
  raw_app_meta_data,
  raw_user_meta_data,
  created_at,
  updated_at
)
select
  '00000000-0000-0000-0000-000000000000'::uuid,
  gen_random_uuid(),
  'authenticated',
  'authenticated',
  batch.email,
  '', '', '', '', '', '', '', '',
  '{"provider":"email","providers":["email"]}'::jsonb,
  '{}'::jsonb,
  clock_timestamp(),
  clock_timestamp()
from email_batch as batch
where not exists (
  select 1 from auth.users as existing where existing.email = batch.email
);

select private.ensure_auth_user_profile(auth_user.id)
from email_batch as batch
join auth.users as auth_user on auth_user.email = batch.email;

create temporary table batch_profiles on commit drop as
select batch.email, link.profile_id
from email_batch as batch
join auth.users as auth_user on auth_user.email = batch.email
join private.auth_user_links as link on link.auth_user_id = auth_user.id;

-- Seed approved requests directly. This intentionally tests the worker after
-- the approval decision; approval-RPC behavior is covered by pgTAP separately.
insert into private.offering_access_requests (
  offering_id,
  requester_profile_id,
  requested_role,
  reason,
  status,
  decision_source,
  decided_at,
  decided_by
)
select
  offering.id,
  profile.profile_id,
  'participant',
  'real GitHub email invitation test',
  'approved',
  'owner',
  clock_timestamp(),
  link.profile_id
from batch_profiles as profile
cross join public.offerings as offering
join private.auth_user_links as link
  on link.auth_user_id = :'test_owner_auth_user_id'::uuid
where offering.offering_key = :'test_offering_key'
  and not exists (
    select 1
    from private.offering_access_requests as existing
    where existing.offering_id = offering.id
      and existing.requester_profile_id = profile.profile_id
  );

create temporary table batch_requests on commit drop as
select
  profile.email,
  profile.profile_id,
  offering.id as offering_id,
  request_row.id as access_request_id
from batch_profiles as profile
cross join public.offerings as offering
join lateral (
  select request_row.id
  from private.offering_access_requests as request_row
  where request_row.offering_id = offering.id
    and request_row.requester_profile_id = profile.profile_id
    and request_row.status = 'approved'
  order by request_row.requested_at desc
  limit 1
) as request_row on true
where offering.offering_key = :'test_offering_key';

-- Email-first access has no provider user ID until the invitation is accepted.
insert into private.external_offering_access (
  offering_id,
  profile_id,
  access_request_id,
  invitation_method,
  invitation_target,
  state
)
select
  batch.offering_id,
  batch.profile_id,
  batch.access_request_id,
  'email',
  batch.email,
  'not_started'
from batch_requests as batch
on conflict (offering_id, profile_id) do nothing;

-- Queue the real durable repository jobs before acceptance. The worker cannot
-- claim them until it has activated membership after GitHub acceptance.
insert into private.offering_repository_provisioning (
  offering_id,
  profile_id,
  track_key,
  access_request_id,
  external_group_id,
  external_group_handle,
  repository_template_owner,
  repository_template_name
)
select
  batch.offering_id,
  batch.profile_id,
  offering.track_key,
  batch.access_request_id,
  organization.external_group_id,
  organization.external_group_handle,
  organization.repository_template_owner,
  organization.repository_template_name
from batch_requests as batch
join public.offerings as offering on offering.id = batch.offering_id
join private.track_external_groups as organization
  on organization.track_key = offering.track_key
on conflict (offering_id, profile_id) do nothing;

select
  email,
  profile_id,
  access_request_id,
  offering_id
from batch_requests
order by email;

commit;
