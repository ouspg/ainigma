-- Disposable fake-platform durability test fixture.
--
-- Seeds one published offering on the provider kind 'fake' with fifteen
-- approved student scenarios covering the invitation, reconciliation, and
-- repository-provisioning durability tests in
-- the worker's test-only durability module. Run it after a local database
-- reset so every scenario starts from the same durable state.
--
-- Scenario map (student number -> starting state):
--   1  not_started (email)             invitation idempotency across restarts
--   2  not_started (email)             manual invitation adoption
--   3  not_started (email)             duplicate provider invitation
--   4  not_started (email)             transient invitation failure
--   5  not_started (email)             acceptance -> active -> repository
--   6  not_started (external_user_id)  retryable repository failure
--   7  not_started (external_user_id)  non-retryable repository failure
--   8  active (external_user_id)       crashed job lease recovery
--   9  active (external_user_id)       rate-limited platform pause
--   10 active (external_user_id)       completion idempotency
--   11 active (external_user_id)       transient snapshot failure
--   12 active (external_user_id)       member absence revocation
--   13 active (external_user_id)       SSO check failure
--   14 invitation_pending (email)      SSO state recording
--   15 active (external_user_id)       group ID mismatch
--
-- Apply against a disposable database, then run the ignored tests with:
--   cargo test -p ainigma-external-access-worker -- --ignored --test-threads=1

do $fixture$
begin

create temporary table fake_context (
  test_release_id uuid,
  test_orch_release_id uuid
) on commit drop;

insert into auth.users (
  instance_id, id, aud, role, email,
  confirmation_token, recovery_token,
  email_change_token_current, email_change_token_new, email_change,
  phone_change_token, phone_change, reauthentication_token,
  raw_app_meta_data, raw_user_meta_data, created_at, updated_at
) values (
  '00000000-0000-0000-0000-000000000000'::uuid,
  md5('fake-durability-owner')::uuid,
  'authenticated', 'authenticated', 'fake-durability-owner@example.com',
  '', '', '', '', '', '', '', '',
  '{"provider":"email","providers":["email"]}'::jsonb,
  '{}'::jsonb,
  clock_timestamp(), clock_timestamp()
) on conflict (id) do nothing;

perform private.ensure_auth_user_profile(md5('fake-durability-owner')::uuid);

create temporary table fake_owner on commit drop as
select link.profile_id
from private.auth_user_links as link
where link.auth_user_id = md5('fake-durability-owner')::uuid;

-- Definition, external group, release, and offering.
insert into private.course_definition_external_groups (
  course_definition_key,
  provider_kind,
  provider_issuer,
  external_group_id,
  external_group_handle,
  repository_template_owner,
  repository_template_name,
  email_domain_enforced
) values (
  'fake-durability-definition',
  'fake',
  'fake-issuer',
  'fake-group-1',
  'fake-group',
  'fake-templates',
  'fake-submission-template',
  true
) on conflict (course_definition_key) do nothing;

insert into fake_context (test_release_id)
select private.register_course_definition_release(
  'fake-durability-definition',
  repeat('0', 40),
  repeat('0', 64),
  'fake-durability-test'
);

-- The allowed invitation email domain (the worker and the database both
-- enforce it for email invitations).
insert into private.course_definition_external_email_domains (
  course_definition_key, domain_suffix
) values (
  'fake-durability-definition', 'fake.example.edu'
) on conflict (course_definition_key, domain_suffix) do nothing;

perform private.branch_course_offering(
  'fake-durability-test',
  (select test_release_id from fake_context),
  'FAKE',
  (select profile_id from fake_owner)
);

update public.courses
set status = 'published'
where offering_key = 'fake-durability-test';

-- A second offering with a dedicated provider kind ('fake-orch') for the
-- webhook orchestration tests: their unfiltered passes must only touch
-- these rows, never the main offering's scenarios.
insert into private.course_definition_external_groups (
  course_definition_key,
  provider_kind,
  provider_issuer,
  external_group_id,
  external_group_handle,
  repository_template_owner,
  repository_template_name,
  email_domain_enforced
) values (
  'fake-durability-orch-definition',
  'fake-orch',
  'fake-issuer',
  'fake-orch-group-1',
  'fake-orch-group',
  'fake-templates',
  'fake-submission-template',
  true
) on conflict (course_definition_key) do nothing;

insert into private.course_definition_external_email_domains (
  course_definition_key, domain_suffix
) values (
  'fake-durability-orch-definition', 'fake.example.edu'
) on conflict (course_definition_key, domain_suffix) do nothing;

update fake_context
set test_orch_release_id = private.register_course_definition_release(
  'fake-durability-orch-definition',
  repeat('0', 40),
  repeat('0', 64),
  'fake-durability-orch'
);

perform private.branch_course_offering(
  'fake-durability-orch',
  (select test_orch_release_id from fake_context),
  'FAKE2',
  (select profile_id from fake_owner)
);

update public.courses
set status = 'published'
where offering_key = 'fake-durability-orch';

create temporary table fake_orch_students on commit drop as
select * from (values
  (1, 'orch-01@fake.example.edu', 'fake-user-orch-1', 'fake-login-orch-1'),
  (2, 'orch-02@fake.example.edu', 'fake-user-orch-2', 'fake-login-orch-2'),
  (3, 'orch-03@fake.example.edu', 'fake-user-orch-3', 'fake-login-orch-3')
) as scenarios (number, email, external_user_id, external_user_handle);

create temporary table fake_orch_auth on commit drop as
select
  md5(s.email) as auth_user_id,
  s.email
from fake_orch_students as s;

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
from fake_orch_auth as auth
on conflict (id) do nothing;

perform private.ensure_auth_user_profile(auth.auth_user_id::uuid)
from fake_orch_auth as auth;

insert into private.course_access_requests (
  course_id, requester_profile_id, requested_role, reason,
  status, decision_source, decided_at, decided_by
)
select
  course.id,
  link.profile_id,
  'learner',
  'fake platform durability test (orchestration)',
  'approved',
  'owner',
  clock_timestamp(),
  owner.profile_id
from fake_orch_students as s
join fake_orch_auth as auth on auth.email = s.email
join private.auth_user_links as link on link.auth_user_id = auth.auth_user_id::uuid
join public.courses as course on course.offering_key = 'fake-durability-orch'
cross join fake_owner as owner
where not exists (
  select 1
  from private.course_access_requests as existing
  where existing.course_id = course.id
    and existing.requester_profile_id = link.profile_id
);

-- Mostly-active access records isolate the orchestration tests. Student 2
-- starts pending so its member webhook covers the approval/invitation flow.
insert into private.external_course_access (
  course_id, profile_id, access_request_id,
  external_group_id, external_group_handle,
  external_user_id, external_user_handle,
  external_invitation_id, invitation_method, invitation_target,
  state, last_checked_at
)
select
  course.id,
  link.profile_id,
  request.id,
  'fake-orch-group-1',
  'fake-orch-group',
  s.external_user_id,
  s.external_user_handle,
  null,
  'external_user_id',
  s.email,
  case when s.number = 2 then 'invitation_pending'::private.external_course_access_state
       else 'active'::private.external_course_access_state end,
  clock_timestamp()
from fake_orch_students as s
join fake_orch_auth as auth on auth.email = s.email
join private.auth_user_links as link on link.auth_user_id = auth.auth_user_id::uuid
join public.courses as course on course.offering_key = 'fake-durability-orch'
join private.course_access_requests as request
  on request.course_id = course.id
 and request.requester_profile_id = link.profile_id
 and request.status = 'approved'
on conflict (course_id, profile_id) do nothing;

insert into private.profile_identifiers (
  profile_id, kind, issuer, scheme_version, normalized_value,
  verified_at, last_verified_at
)
select
  link.profile_id,
  'external_user_id',
  'fake-issuer',
  1,
  s.external_user_id,
  clock_timestamp(),
  clock_timestamp()
from fake_orch_students as s
join fake_orch_auth as auth on auth.email = s.email
join private.auth_user_links as link on link.auth_user_id = auth.auth_user_id::uuid
where not exists (
  select 1
  from private.profile_identifiers as existing
  where existing.profile_id = link.profile_id
    and existing.kind = 'external_user_id'
    and existing.issuer = 'fake-issuer'
    and existing.normalized_value = s.external_user_id
    and existing.revoked_at is null
);

insert into public.course_memberships (
  course_id, profile_id, role, status, created_from_access_request_id
)
select
  course.id,
  link.profile_id,
  'learner',
  'active',
  request.id
from fake_orch_students as s
join fake_orch_auth as auth on auth.email = s.email
join private.auth_user_links as link on link.auth_user_id = auth.auth_user_id::uuid
join public.courses as course on course.offering_key = 'fake-durability-orch'
join private.course_access_requests as request
  on request.course_id = course.id
 and request.requester_profile_id = link.profile_id
 and request.status = 'approved'
where s.number <> 2
on conflict (course_id, profile_id) do nothing;

-- Student scenarios.
create temporary table fake_students on commit drop as
select * from (values
  (1,  'student-01@fake.example.edu', 'email',            null,           'not_started',        null),
  (2,  'student-02@fake.example.edu', 'email',            null,           'not_started',        null),
  (3,  'student-03@fake.example.edu', 'email',            null,           'not_started',        null),
  (4,  'student-04@fake.example.edu', 'email',            null,           'not_started',        null),
  (5,  'student-05@fake.example.edu', 'email',            null,           'not_started',        null),
  (6,  'student-06@fake.example.edu', 'external_user_id', 'fake-user-6',  'not_started',        null),
  (7,  'student-07@fake.example.edu', 'external_user_id', 'fake-user-7',  'not_started',        null),
  (8,  'student-08@fake.example.edu', 'external_user_id', 'fake-user-8',  'active',             'fake-login-8'),
  (9,  'student-09@fake.example.edu', 'external_user_id', 'fake-user-9',  'active',             'fake-login-9'),
  (10, 'student-10@fake.example.edu', 'external_user_id', 'fake-user-10', 'active',             'fake-login-10'),
  (11, 'student-11@fake.example.edu', 'external_user_id', 'fake-user-11', 'active',             'fake-login-11'),
  (12, 'student-12@fake.example.edu', 'external_user_id', 'fake-user-12', 'active',             'fake-login-12'),
  (13, 'student-13@fake.example.edu', 'external_user_id', 'fake-user-13', 'active',             'fake-login-13'),
  (14, 'student-14@fake.example.edu', 'email',            null,           'invitation_pending', null),
  (15, 'student-15@fake.example.edu', 'external_user_id', 'fake-user-15', 'active',             'fake-login-15')
) as scenarios (
  number, email, method, external_user_id, state, external_user_handle
);

create temporary table fake_student_auth on commit drop as
select
  md5(s.email) as auth_user_id,
  s.email
from fake_students as s;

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
insert into private.course_access_requests (
  course_id, requester_profile_id, requested_role, reason,
  status, decision_source, decided_at, decided_by
)
select
  course.id,
  link.profile_id,
  'learner',
  'fake platform durability test',
  'approved',
  'owner',
  clock_timestamp(),
  owner.profile_id
from fake_students as s
join fake_student_auth as auth on auth.email = s.email
join private.auth_user_links as link on link.auth_user_id = auth.auth_user_id::uuid
join public.courses as course on course.offering_key = 'fake-durability-test'
cross join fake_owner as owner
where not exists (
  select 1
  from private.course_access_requests as existing
  where existing.course_id = course.id
    and existing.requester_profile_id = link.profile_id
);

-- External access records in their starting states.
insert into private.external_course_access (
  course_id, profile_id, access_request_id,
  external_group_id, external_group_handle,
  external_user_id, external_user_handle,
  external_invitation_id, invitation_method, invitation_target,
  state, last_checked_at
)
select
  course.id,
  link.profile_id,
  request.id,
  case when s.state = 'not_started' then null else 'fake-group-1' end,
  case when s.state = 'not_started' then null else 'fake-group' end,
  s.external_user_id,
  s.external_user_handle,
  case when s.number = 14 then 'fake-seeded-14' else null end,
  s.method::private.external_invitation_method,
  s.email,
  s.state::private.external_course_access_state,
  clock_timestamp()
from fake_students as s
join fake_student_auth as auth on auth.email = s.email
join private.auth_user_links as link on link.auth_user_id = auth.auth_user_id::uuid
join public.courses as course on course.offering_key = 'fake-durability-test'
join private.course_access_requests as request
  on request.course_id = course.id
 and request.requester_profile_id = link.profile_id
 and request.status = 'approved'
on conflict (course_id, profile_id) do nothing;

-- Verified stable identities for the external-user-ID scenarios. The
-- confirmation RPC requires the identifier to exist before it can bind
-- the handle.
insert into private.profile_identifiers (
  profile_id, kind, issuer, scheme_version, normalized_value,
  verified_at, last_verified_at
)
select
  link.profile_id,
  'external_user_id',
  'fake-issuer',
  1,
  s.external_user_id,
  clock_timestamp(),
  clock_timestamp()
from fake_students as s
join fake_student_auth as auth on auth.email = s.email
join private.auth_user_links as link on link.auth_user_id = auth.auth_user_id::uuid
where s.external_user_id is not null
  and not exists (
    select 1
    from private.profile_identifiers as existing
    where existing.profile_id = link.profile_id
      and existing.kind = 'external_user_id'
      and existing.issuer = 'fake-issuer'
      and existing.normalized_value = s.external_user_id
      and existing.revoked_at is null
  );

-- Active learner memberships for the already-active scenarios.
insert into public.course_memberships (
  course_id, profile_id, role, status, created_from_access_request_id
)
select
  course.id,
  link.profile_id,
  'learner',
  'active',
  request.id
from fake_students as s
join fake_student_auth as auth on auth.email = s.email
join private.auth_user_links as link on link.auth_user_id = auth.auth_user_id::uuid
join public.courses as course on course.offering_key = 'fake-durability-test'
join private.course_access_requests as request
  on request.course_id = course.id
 and request.requester_profile_id = link.profile_id
 and request.status = 'approved'
where s.state = 'active'
on conflict (course_id, profile_id) do nothing;

-- Durable repository jobs, queued before access is active. The worker
-- cannot claim them until the access record is active.
insert into private.course_repository_provisioning (
  course_id, profile_id, course_definition_key, access_request_id,
  external_group_id, external_group_handle,
  repository_template_owner, repository_template_name
)
select
  course.id,
  link.profile_id,
  course.course_definition_key,
  request.id,
  'fake-group-1',
  'fake-group',
  'fake-templates',
  'fake-submission-template'
from fake_students as s
join fake_student_auth as auth on auth.email = s.email
join private.auth_user_links as link on link.auth_user_id = auth.auth_user_id::uuid
join public.courses as course on course.offering_key = 'fake-durability-test'
join private.course_access_requests as request
  on request.course_id = course.id
 and request.requester_profile_id = link.profile_id
 and request.status = 'approved'
on conflict (course_id, profile_id) do nothing;

end
$fixture$;
