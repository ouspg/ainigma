begin;
\ir fixtures/toolkit.sql

select extensions.plan(100);

-- The Auth identity row this suite inserts, generated so it is not hard-coded.
select t.remember(name, pg_catalog.gen_random_uuid()::text)
from unnest(array['requester_identity']) as name;

select extensions.is(
  (
    select count(*)::integer
    from pg_proc as function_row
    join pg_language as language_row on language_row.oid = function_row.prolang
    where function_row.oid = any (array[
      'private.list_external_course_access_to_reconcile()'::regprocedure,
      'public.list_my_courses()'::regprocedure,
      'public.list_my_course_access_requests()'::regprocedure
    ])
      and language_row.lanname = 'sql'
      and function_row.prosqlbody is not null
  ),
  3, 'pure course functions use parsed SQL-standard bodies');
select extensions.ok(
  has_type_privilege('authenticated', 'public.course_access_request_status', 'USAGE')
    and has_type_privilege('authenticated', 'public.course_enrollment_mode', 'USAGE')
    and has_type_privilege('authenticated', 'public.course_roster_identifier_kind', 'USAGE'),
  'authenticated RPC callers can use the public course contract types');
select extensions.ok(
  not has_type_privilege('anon', 'public.course_roster_identifier_kind', 'USAGE')
    and not has_type_privilege('service_role', 'public.course_roster_identifier_kind', 'USAGE'),
  'only the authenticated API role can use the roster identifier contract type');

select t.new_person('requester', 'requester@example.test');

-- This profile has a verified application account but no external-platform
-- identity yet. Email invitation acceptance should bind that identity later.
select t.new_person('emailRequester', 'email-requester@student.oulu.fi');

insert into auth.identities (
  id,
  provider_id,
  user_id,
  identity_data,
  provider,
  created_at,
  updated_at
)
values (
  t.id('requester_identity'),
  '97000001',
  t.user_id('requester'),
  '{"sub":"97000001","user_name":"requester-test","email":"requester@university.example","email_verified":true}',
  'github',
  clock_timestamp(),
  clock_timestamp()
);

select t.remember('requester_profile_id', t.profile('requester')::text);
select t.remember('owner_profile_id', t.profile('owner')::text);
select t.remember('email_requester_profile_id', t.profile('emailRequester')::text);

-- Create a separate published course owned by the seeded owner.

insert into private.course_definition_external_groups (
  course_definition_key,
  provider_kind,
  provider_issuer,
  external_group_id,
  external_group_handle,
  repository_template_owner,
  repository_template_name
)
values
  ('access-gate-course', 'github', 'github', '88000001', 'access-gate-course-test-org', 'shared-template-org', 'course-template'),
  ('access-gate-auto-course', 'github', 'github', '88000002', 'access-gate-auto-course-test-org', 'shared-template-org', 'course-template');
insert into private.course_definition_external_email_domains (
  course_definition_key,
  domain_suffix
)
values
  ('access-gate-course', 'student.oulu.fi'),
  ('access-gate-auto-course', 'student.oulu.fi');
select t.act('ainigma_maintenance',
  $$select private.sync_auth_identity(t.id('requester_identity'))$$);
select t.act('ainigma_maintenance',
  $$select private.branch_course_offering(
    'access-gate-course-test',
    private.register_course_definition_release(
      'access-gate-course', '4444444444444444444444444444444444444444',
      '4444444444444444444444444444444444444444444444444444444444444444',
      'test:access-gate-course:release-1'
    ),
    'ACCESS-TEST',
    t.id('owner_profile_id')
  )$$);
update public.courses
set status = 'published'
where offering_key = 'access-gate-course-test';
select t.remember('course_id',
  (select id::text from public.courses where offering_key = 'access-gate-course-test'));
select t.act('ainigma_maintenance',
  $$select private.branch_course_offering(
    'access-gate-auto-course-test',
    private.register_course_definition_release(
      'access-gate-auto-course', '5555555555555555555555555555555555555555',
      '5555555555555555555555555555555555555555555555555555555555555555',
      'test:access-gate-auto-course:release-1'
    ),
    'ACCESS-AUTO-TEST',
    t.id('owner_profile_id')
  )$$);
update public.courses
set status = 'published', enrollment_mode = 'allowlist_auto'
where offering_key = 'access-gate-auto-course-test';
select t.remember('auto_course_id',
  (select id::text from public.courses where offering_key = 'access-gate-auto-course-test'));

-- Identity fixture setup uses the schema administrator; maintenance is not an identity issuer.

select private.upsert_verified_identifier(
  t.id('email_requester_profile_id'),
  'email',
  'github',
  1,
  'email-requester@student.oulu.fi',
  clock_timestamp(),
  t.user_id('emailRequester'),
  null
);
select t.act('ainigma_maintenance',
  $$insert into private.course_roster_allowlist (
    course_id, identifier_kind, identifier_issuer, identifier_scheme_version,
    normalized_identifier_value, source
  )
  values (t.id('course_id'), 'external_user_id', 'github', 1, '97000001', 'test roster'), (
    t.id('auto_course_id'), 'external_user_id', 'github', 1, '97000001', 'test auto roster'
  ), (
    t.id('auto_course_id'), 'email', 'github', 1, 'email-requester@student.oulu.fi',
    'test auto email roster'
  )$$);
select t.is('anon',
  $$select count(*)::bigint
  from public.list_available_courses()
  where offering_key = 'access-gate-course-test'$$,
  1::bigint, 'anonymous users can discover a published offering through the catalog RPC');
update public.courses
set status = 'draft'
where offering_key = 'access-gate-auto-course-test';
select t.is('requester',
  $$select count(*)::bigint
  from public.list_available_courses()
  where offering_key = 'access-gate-course-test'$$,
  1::bigint, 'the course catalog includes published offerings');
select t.is('requester',
  $$select count(*)::bigint
  from public.list_available_courses()
  where offering_key = 'access-gate-auto-course-test'$$,
  0::bigint, 'the course catalog excludes draft offerings');
update public.courses
set status = 'archived'
where offering_key = 'access-gate-auto-course-test';
select t.is('requester',
  $$select count(*)::bigint
  from public.list_available_courses()
  where offering_key = 'access-gate-auto-course-test'$$,
  0::bigint, 'the course catalog excludes archived offerings');
update public.courses
set status = 'published'
where offering_key = 'access-gate-auto-course-test';

select t.is('requester',
  $$select public.request_course_access('access-gate-course-access-gate-course-test', 'I am enrolled in the university course.')->>'state'$$,
  'pending', 'a participant can submit a request with a reason');
select t.is('requester',
  $$select jsonb_array_length(public.list_my_courses()->'courses')$$, 0,
  'a requester cannot access course content before approval');
select t.is('requester',
  $$select count(*)::bigint from public.list_my_course_access_requests() where status = 'pending'$$,
  1::bigint, 'the participant sees their pending request');
select t.denied('requester',
  $$select count(*) from public.list_course_access_requests('access-gate-course-access-gate-course-test', 'pending', 'all')$$,
  'PT404', 'course_not_found', 'a participant cannot inspect the staff access-request queue');
select t.denied('requester',
  $$select public.approve_course_access_requests('access-gate-course-access-gate-course-test')$$,
  'PT404', 'course_not_found', 'a participant cannot approve access requests');
select t.denied('requester',
  $$select public.reject_course_access_requests('access-gate-course-access-gate-course-test')$$,
  'PT404', 'course_not_found', 'a participant cannot reject access requests');

select t.is('owner',
  $$select external_user_id
  from public.list_course_access_requests(
    'access-gate-course-access-gate-course-test', 'pending', null
  )$$,
  '97000001', 'the staff request listing returns the requester external user ID');
select t.is('owner',
  $$select count(*)::bigint
  from public.list_course_access_requests(
    'access-gate-course-access-gate-course-test',
    (
      select request_args.status
      from jsonb_to_record('{"status":"pending"}'::jsonb)
        as request_args(status public.course_access_request_status)
    ),
    'preauthorized'
  )$$,
  1::bigint,
  'the owner can pass JSON-decoded status to the RPC and filter by trusted roster authorization');
select t.denied('owner',
  $$select count(*) from public.list_course_access_requests('access-gate-course-access-gate-course-test', 'pending', 'all')$$,
  'PT400', 'invalid_authorization_filter',
  'staff authorization filters reject values outside the shared enum');
select t.is('owner',
  $$select public.approve_course_access_requests('access-gate-course-access-gate-course-test')$$, 1,
  'the owner can approve all pending requests');
select t.is('requester',
  $$select external_access_state::text
  from public.list_my_course_access_requests()
  limit 1$$,
  'not_started'::text, 'approval starts external GitHub access provisioning');
select t.is('requester',
  $$select jsonb_array_length(public.list_my_courses()->'courses')$$, 0,
  'approval alone does not grant course access');
select t.is('requester',
  $$select count(*)::bigint from public.list_my_activity(null, 50)$$, 0::bigint,
  'approval alone does not notify that course access was granted');
select t.denied('requester',
  $$select public.request_my_course_repository('access-gate-course-access-gate-course-test')$$,
  'PT403', 'course_repository_request_not_allowed',
  'repository provisioning cannot be requested before GitHub access is active');
select t.denied('ainigma_maintenance',
  $$select private.record_external_course_access_invitation(
    t.id('course_id'), t.id('requester_profile_id'), 'email', 'requester@example.com', '98000000'
  )$$,
  '22023', 'email_domain_not_allowed', 'email invitations reject domains outside the institution');
select t.denied('ainigma_maintenance',
  $$select private.record_external_course_access_invitation(
    t.id('course_id'), t.id('requester_profile_id'), 'email', 'requester@notoulu.fi', '98000000'
  )$$,
  '22023', 'email_domain_not_allowed', 'email invitations reject lookalike domains');
select t.denied('ainigma_maintenance',
  $$select private.record_external_course_access_invitation(
    t.id('course_id'), t.id('requester_profile_id'), 'email', 'requester@.oulu.fi', '98000003'
  )$$,
  '22023', 'email_domain_not_allowed', 'email invitations reject empty subdomains');
select t.denied('ainigma_maintenance',
  $$select private.record_external_course_access_invitation(
    t.id('course_id'), t.id('requester_profile_id'), 'email', 'requester@dept..oulu.fi', '98000004'
  )$$,
  '22023', 'email_domain_not_allowed', 'email invitations reject malformed subdomains');
select t.act('ainigma_maintenance',
  $$select private.record_external_course_access_invitation(
    t.id('course_id'), t.id('requester_profile_id'), 'email', 'requester@student.oulu.fi',
    '98000001'
  )$$);
select t.act('ainigma_maintenance',
  $$select private.record_external_course_access_invitation(
    t.id('course_id'), t.id('requester_profile_id'), 'email', 'requester@dept.student.oulu.fi',
    '98000002'
  )$$);
select t.act('ainigma_maintenance',
  $$select private.record_external_course_access_invitation(
    t.id('course_id'), t.id('requester_profile_id'), 'email', 'requester@student.oulu.fi',
    '98000001'
  )$$);
select t.act('ainigma_maintenance',
  $$select private.record_external_course_access_invitation(
    t.id('course_id'), t.id('requester_profile_id'), 'email', 'requester@student.oulu.fi',
    '98000001'
  )$$);
select t.is('requester',
  $$select external_access_state::text
  from public.list_my_course_access_requests()
  limit 1$$,
  'invitation_pending'::text, 'the trusted integration can record that an invitation is pending');
select extensions.is(
  (select jsonb_build_object('invitation_method', invitation_method::text, 'invitation_target', invitation_target::text, 'external_invitation_id', external_invitation_id::text)
  from private.external_course_access
  where course_id = t.id('course_id')
    and profile_id = t.id('requester_profile_id')),
  jsonb_build_object('invitation_method', 'email'::text, 'invitation_target', 'requester@student.oulu.fi'::text, 'external_invitation_id', '98000001'::text),
  'the invitation method is stored; the allowed invitation target is stored; the exact GitHub organization invitation ID is stored');
select extensions.throws_ok(
  $$select private.confirm_external_course_access(
    t.id('course_id'), t.id('requester_profile_id'), '88000001', 'access-gate-course-test-org',
    '98000001', '99999999', 'requester-test'
  )$$,
  '42501', 'external_identity_mismatch',
  'a mismatched GitHub identity cannot activate course access');
select extensions.throws_ok(
  $$select private.confirm_external_course_access(
    t.id('course_id'), t.id('requester_profile_id'), '88000002', 'access-gate-auto-course-test-org',
    '98000001', '97000001', 'requester-test'
  )$$,
  '42501', 'external_group_mismatch',
  'a GitHub organization configured for another course cannot activate this offering');
select extensions.throws_ok(
  $$select private.confirm_external_course_access(
    t.id('course_id'), t.id('requester_profile_id'), '88000001', 'access-gate-course-test-org',
    '98000002', '97000001', 'requester-test'
  )$$,
  '42501', 'external_invitation_mismatch',
  'a different GitHub invitation cannot activate this offering');
select t.act('ainigma_maintenance',
  $$select private.confirm_external_course_access(
    t.id('course_id'), t.id('requester_profile_id'), '88000001', 'access-gate-course-test-org',
    '98000001', '97000001', 'requester-test'
  )$$);

select extensions.is(
  (select count(*)::text || '/' || min(activity.event_kind::text) || '/' ||
     bool_and(activity.course_membership_event_id is not null)::text
  from private.participant_activity_events as activity
  where activity.course_id = t.id('course_id')
    and activity.profile_id = t.id('requester_profile_id')),
  '1/course_access_granted/true'::text,
  'membership activation records one activity linked to its immutable audit event');
select extensions.ok(
  exists (
    select 1
    from private.participant_activity_events as activity
    join realtime.messages as message
      on (message.payload ->> 'event_id')::bigint = activity.event_id
    where activity.course_id = t.id('course_id')
      and activity.profile_id = t.id('requester_profile_id')
      and activity.event_kind = 'course_access_granted'
      and message.topic = 'user:' || t.user_id('requester')
      and message.extension = 'broadcast'
      and message.event = 'activity_changed'
      and message.private
  ),
  'course access activation emits the private activity wake-up signal');
select t.is('requester',
  $$select jsonb_array_length(public.list_my_courses()->'courses')$$, 1,
  'confirmed GitHub organization membership activates course access');
select t.is('requester',
  $$select activity_kind::text || '/' || (assignment_id is null)::text || '/' ||
     (assignment_key is null)::text
  from public.list_my_activity(null, 50)
  where offering_key = 'access-gate-course-test'
    and activity_kind = 'course_access_granted'$$,
  'course_access_granted/true/true'::text,
  'the participant activity API exposes granted course access without an assignment target');
select t.is('requester',
  $$select (public.request_course_access('access-gate-course-access-gate-course-test', null)->>'state')$$,
  'active', 'a repeated request returns the existing active course');
select t.is('requester',
  $$select public.get_my_course_repository('access-gate-course-access-gate-course-test')->>'state'$$,
  'not_requested', 'course access activation does not automatically request a repository');
select extensions.is(
  (select external_user_handle
  from private.external_course_access
  where course_id = t.id('course_id')
    and profile_id = t.id('requester_profile_id')),
  'requester-test'::text, 'confirmed membership stores the current GitHub username handle');
select t.row_count('private.course_repository_provisioning',
  jsonb_build_object('course_id', t.id('course_id'), 'profile_id', t.id('requester_profile_id')), 0,
  'GitHub confirmation leaves repository provisioning unrequested');
select t.is('requester',
  $$select public.request_my_course_repository('access-gate-course-access-gate-course-test')->>'state'$$,
  'queued'::text, 'an active participant can explicitly request a repository');
select t.is('requester',
  $$select public.request_my_course_repository('access-gate-course-access-gate-course-test')->>'state'$$,
  'queued'::text, 'repeating the repository request returns the existing job');

-- Asking again revives only a job a revocation blocked, which needs active
-- access to reach; one blocked for any other reason stays blocked, so a participant
-- cannot buy unlimited retries.
savepoint blocked_repository;
update private.course_repository_provisioning
set state = 'blocked', last_error = 'repository_access_or_attempts_exhausted', attempt_count = 8, lease_token = null
where course_id = t.id('course_id') and profile_id = t.id('requester_profile_id');
select t.act('requester', $$select public.request_my_course_repository('access-gate-course-access-gate-course-test')$$);
select t.row_count('private.course_repository_provisioning', jsonb_build_object('course_id', t.id('course_id'),
    'profile_id', t.id('requester_profile_id'), 'state', 'blocked', 'attempt_count', 8),
  1, 'asking again does not retry a job blocked for exhausted attempts');
update private.course_repository_provisioning set last_error = 'course_membership_revoked'
where course_id = t.id('course_id') and profile_id = t.id('requester_profile_id');
select t.act('requester', $$select public.request_my_course_repository('access-gate-course-access-gate-course-test')$$);
select t.row_count('private.course_repository_provisioning', jsonb_build_object('course_id', t.id('course_id'),
    'profile_id', t.id('requester_profile_id'), 'state', 'queued', 'attempt_count', 0),
  1, 'asking again with active access revives a job a revocation blocked');
rollback to savepoint blocked_repository;
select extensions.is(
  (select jsonb_build_object('state', state::text, 'external_group_handle', external_group_handle::text, 'value_3', repository_template_owner || '/' || repository_template_name)
  from private.course_repository_provisioning
  where course_id = t.id('course_id')
    and profile_id = t.id('requester_profile_id')),
  jsonb_build_object('state', 'queued'::text, 'external_group_handle', 'access-gate-course-test-org'::text, 'value_3', 'shared-template-org/course-template'::text),
  'the explicit request queues one repository job for the offering and profile; repository job stores the configured GitHub organization; repository job snapshots a template source that may differ from the target organization');
select t.remember('repository_lease_token',
  t.value('ainigma_maintenance', $$select lease_token::text
     from private.claim_course_repository_provisioning(
       1, t.id('course_id'), t.id('requester_profile_id')
     )$$));
select extensions.is(
  (select repository_name
  from private.course_repository_provisioning
  where course_id = t.id('course_id')
    and profile_id = t.id('requester_profile_id')),
  'submissions-access-gate-course-test-requester-test'::text,
  'repository claim generates the offering and username repository name');
select t.act('ainigma_maintenance',
  $$select private.record_course_repository_provisioning_failure(
    t.id('course_id'), t.id('requester_profile_id'), t.id('repository_lease_token'),
    'repository_create_http_500', true
  )$$);
select extensions.is(
  (select state::text
  from private.course_repository_provisioning
  where course_id = t.id('course_id')
    and profile_id = t.id('requester_profile_id')),
  'retry_wait'::text, 'a retryable repository failure waits with bounded backoff');
update pgmq.q_course_repositories
set vt = clock_timestamp()
where msg_id = (select work_message_id from private.course_repository_provisioning
  where course_id = t.id('course_id')
    and profile_id = t.id('requester_profile_id'));
update private.external_course_access
set external_user_handle = 'requester-renamed'
where course_id = t.id('course_id')
  and profile_id = t.id('requester_profile_id');
select t.replace('repository_lease_token',
  t.value('ainigma_maintenance', $$select lease_token::text
     from private.claim_course_repository_provisioning(
       1, t.id('course_id'), t.id('requester_profile_id')
     )$$));
select extensions.is(
  (select repository_name
  from private.course_repository_provisioning
  where course_id = t.id('course_id')
    and profile_id = t.id('requester_profile_id')),
  'submissions-access-gate-course-test-requester-test'::text,
  'repository retries preserve the first selected name after a username change');
select t.act('ainigma_maintenance',
  $$select private.complete_course_repository_provisioning(
    t.id('course_id'), t.id('requester_profile_id'), t.id('repository_lease_token'), '99000001',
    'submissions-access-gate-course-test-requester-test',
    'https://github.example.test/access-gate-course-test-requester-test'
  )$$);
select extensions.is(
  (select state::text
  from private.course_repository_provisioning
  where course_id = t.id('course_id')
    and profile_id = t.id('requester_profile_id')),
  'ready'::text, 'repository completion records the ready state');
select extensions.is(
  (select count(*)::text || '/' || min(event_kind::text)
  from private.participant_activity_events
  where course_id = t.id('course_id')
    and profile_id = t.id('requester_profile_id')
    and repository_profile_id = t.id('requester_profile_id')),
  '1/repository_ready'::text, 'repository completion records one typed participant activity event');
select t.act('ainigma_maintenance',
  $$select private.complete_course_repository_provisioning(
    t.id('course_id'), t.id('requester_profile_id'), t.id('repository_lease_token'), '99000001',
    'submissions-access-gate-course-test-requester-test',
    'https://github.example.test/access-gate-course-test-requester-test'
  )$$);
select t.row_count('private.course_repository_provisioning',
  jsonb_build_object('course_id', t.id('course_id'), 'profile_id', t.id('requester_profile_id')), 1,
  'repeating repository completion does not create a duplicate job');
select t.row_count('private.participant_activity_events',
  jsonb_build_object('course_id', t.id('course_id'), 'repository_profile_id', t.id('requester_profile_id')),
  1, 'repeating repository completion does not create duplicate activity');
select t.is('requester',
  $$select public.get_my_course_repository('access-gate-course-access-gate-course-test')->>'state'$$,
  'ready'::text, 'the participant can read the completed repository state');
select t.is('requester',
  $$select activity_kind::text || '/' || (assignment_id is null)::text || '/' || (assignment_key is null)::text
  from public.list_my_activity(null, 50)
  where offering_key = 'access-gate-course-test'
    and activity_kind = 'repository_ready'$$,
  'repository_ready/true/true'::text,
  'the participant activity API exposes repository readiness without an assignment target');
select extensions.throws_ok(
  $$
    update private.course_repository_provisioning
    set external_group_id = 99999999
    where course_id = t.id('course_id')
      and profile_id = t.id('requester_profile_id')
  $$,
  '23503', null, 'a repository job cannot be connected to a different GitHub organization');
select t.is('requester',
  $$select (public.request_course_access('access-gate-auto-course-access-gate-auto-course-test', null)->>'state')$$,
  'awaiting_external_access',
  'allowlist_auto skips staff approval but still waits for GitHub access');
select t.is('requester',
  $$select jsonb_array_length(public.list_my_courses()->'courses')$$, 1,
  'automatic approval alone does not grant the second course');
select t.act('ainigma_maintenance',
  $$select private.record_external_course_access_invitation(
    t.id('auto_course_id'), t.id('requester_profile_id'), 'external_user_id', '97000001', '98000002'
  )$$);
select t.act('ainigma_maintenance',
  $$select private.confirm_external_course_access(
    t.id('auto_course_id'), t.id('requester_profile_id'), '88000002',
    'access-gate-auto-course-test-org', '98000002', '97000001', 'requester-test'
  )$$);
select t.is('requester',
  $$select jsonb_array_length(public.list_my_courses()->'courses')$$, 2,
  'GitHub confirmation activates the automatically approved course');
update public.courses
set status = 'archived'
where id = t.id('auto_course_id');
select t.is('requester',
  $$select public.get_my_course_repository('access-gate-auto-course-access-gate-auto-course-test')->>'state'$$,
  'unavailable'::text,
  'an archived offering without a repository does not offer a new provisioning request');
update public.courses
set status = 'published'
where id = t.id('auto_course_id');

-- An approved request can start an email invitation before the profile has a
-- linked GitHub identity. Acceptance binds the provider identity atomically.

select t.remember('email_request_id',
  t.value('emailRequester', $$select public.request_course_access('access-gate-course-access-gate-course-test', 'email invitation identity binding')->>'request_id'$$));
select t.is('emailRequester',
  $$select public.request_course_access('access-gate-course-access-gate-course-test', null)->>'state'$$,
  'pending'::text, 'a profile without an external identity can request course access');
select t.denied('emailRequester',
  $$select public.request_course_access('access-gate-auto-course-access-gate-auto-course-test', null)$$,
  'PT403', 'external_identity_not_provisioned',
  'an email allowlist does not implicitly select email invitation dispatch');
select t.denied('owner',
  $$select public.approve_course_access_requests(
    'access-gate-course-access-gate-course-test', array[t.id('email_request_id')]
  )$$,
  'PT403', 'external_identity_not_provisioned',
  'ordinary approval requires a stable external identity');
-- Explicit administrator-selected email flow. Normal approval never creates it.
update private.course_access_requests set status = 'approved', decided_at = clock_timestamp(),
  decided_by = t.id('owner_profile_id')
where id = t.id('email_request_id');
insert into private.external_course_access(course_id, profile_id, access_request_id, invitation_method, invitation_target)
values(t.id('course_id'),
  t.id('email_requester_profile_id'),
  t.id('email_request_id'), 'email', 'email-requester@student.oulu.fi');
select extensions.is(
  (select external_user_id::text
  from private.external_course_access
  where course_id = t.id('course_id')
    and profile_id = t.id('email_requester_profile_id')),
  null::text, 'email-first external access starts without a provider user ID');
select private.record_external_course_access_invitation(
  t.id('course_id'),
  t.id('email_requester_profile_id'),
  'email',
  'email-requester@student.oulu.fi',
  '98000003'
);
select extensions.is(
  (select state
  from private.external_course_access
  where course_id = t.id('course_id')
    and profile_id = t.id('email_requester_profile_id')),
  'invitation_pending'::private.external_course_access_state,
  'email-first access records the invitation before acceptance');
select extensions.throws_ok(
  $$update private.external_course_access
  set state = 'active'
  where course_id = t.id('course_id')
    and profile_id = t.id('email_requester_profile_id')$$,
  '23514', null, 'email-first access cannot become active without a bound provider identity');
select private.confirm_external_course_access(
  t.id('course_id'),
  t.id('email_requester_profile_id'),
  '88000001',
  'access-gate-course-test-org',
  '98000003',
  '97000002',
  'email-requester-test'
);
select extensions.is(
  (select external_user_id::text
  from private.external_course_access
  where course_id = t.id('course_id')
    and profile_id = t.id('email_requester_profile_id')),
  '97000002'::text, 'accepted email invitation binds the provider user ID');
select t.is('emailRequester',
  $$select jsonb_array_length(public.list_my_courses()->'courses')$$, 1,
  'accepted email invitation activates the provisional profile');
select t.act('ainigma_maintenance',
  $$select private.record_external_course_access_check_failure(
    t.id('auto_course_id'), t.id('requester_profile_id'), 'external_request_failed'
  )$$);
select extensions.is(
  (select state
  from private.external_course_access
  where course_id = t.id('auto_course_id')
    and profile_id = t.id('requester_profile_id')),
  'active'::private.external_course_access_state,
  'a transient GitHub check failure preserves confirmed access');
select t.act('ainigma_maintenance',
  $$select private.confirm_external_course_access(
    t.id('auto_course_id'), t.id('requester_profile_id'), '88000002',
    'access-gate-auto-course-test-org', '98000002', '97000001', 'requester-test'
  )$$);
select extensions.is(
  private.record_external_course_access_membership_absence(
    t.id('auto_course_id'),
    t.id('requester_profile_id')
  ),
  false, 'one missing member snapshot does not revoke offering access');
select extensions.is(
  private.record_external_course_access_membership_absence(
    t.id('auto_course_id'),
    t.id('requester_profile_id')
  ),
  false, 'two consecutive missing snapshots still preserve offering access');
select extensions.is(
  private.record_external_course_access_membership_absence(
    t.id('auto_course_id'),
    t.id('requester_profile_id')
  ),
  true, 'three consecutive missing snapshots revoke offering access');
select t.is('requester',
  $$select jsonb_array_length(public.list_my_courses()->'courses')$$, 1,
  'revoked GitHub membership removes local access to that offering');
select t.is('requester',
  $$select (public.list_my_courses()->'inactive_memberships'->0->>'membership_status')$$,
  'revoked'::text, 'revoked GitHub membership records a revoked local membership');

-- The GitHub group dropping a participant is a lapse they may fix by asking
-- again; course staff revoking them is final until staff restore it. Each
-- step below tries to cross from the second case back into the first.
savepoint revocation_sources;
select t.is('requester', $$select public.get_my_course_access_state('access-gate-auto-course-access-gate-auto-course-test')::text$$,
  'requestable', 'a participant the GitHub group dropped may request access again');
select t.is('requester', $$select public.request_course_access('access-gate-auto-course-access-gate-auto-course-test', 'rejoined the organization')->>'state'$$,
  'pending', 'their new request waits for staff instead of the allowlist');
select t.act('ainigma_maintenance', $$select private.transition_course_membership(t.id('auto_course_id'),
  t.id('requester_profile_id'), 'participant', 'revoked', t.profile('owner'), 'staff decision')$$);
select t.is('requester', $$select public.get_my_course_access_state('access-gate-auto-course-access-gate-auto-course-test')::text$$,
  'revoked', 'staff revoking a membership the group already ended makes it their decision');
select t.row_count('private.course_access_requests', jsonb_build_object('course_id', t.id('auto_course_id'),
    'requester_profile_id', t.id('requester_profile_id'), 'status', 'pending'),
  0, 'the staff revocation answers the participant''s open request');
select t.denied('requester', $$select public.request_course_access('access-gate-auto-course-access-gate-auto-course-test', 'let me back in')$$,
  'PT403', 'course_membership_revoked', 'a participant revoked by staff cannot request access again');
select t.is('owner', $$select public.approve_course_access_requests('access-gate-auto-course-access-gate-auto-course-test', null)$$,
  0, 'approving every pending request does not restore a participant staff revoked');
select t.act('ainigma_maintenance',
  $$select private.confirm_external_course_access(
    t.id('auto_course_id'), t.id('requester_profile_id'), '88000002',
    'access-gate-auto-course-test-org', '98000002', '97000001', 'requester-test'
  )$$);
select t.remember('forged_approval', t.value('ainigma_maintenance',
  $$insert into private.course_access_requests (course_id, requester_profile_id, status, decision_source, decided_at)
  values (t.id('auto_course_id'), t.id('requester_profile_id'), 'approved', 'allowlist', clock_timestamp())
  returning id::text$$));
select t.act('ainigma_maintenance',
  $$select private.activate_course_membership_from_request(t.id('forged_approval'), 'forged approval')$$);
select t.row_count('public.course_memberships', jsonb_build_object('course_id', t.id('auto_course_id'),
    'profile_id', t.id('requester_profile_id'), 'status', 'revoked', 'revocation_source', 'course_staff'),
  1, 'neither a replayed GitHub confirmation nor an approved request reopens a staff revocation');
select extensions.throws_ok(
  $$update public.course_memberships set revocation_source = null
  where course_id = t.id('auto_course_id') and profile_id = t.id('requester_profile_id')$$,
  '23514', null, 'a revoked membership always records who revoked it');
select t.act('ainigma_maintenance', $$select private.transition_course_membership(t.id('auto_course_id'),
  t.id('requester_profile_id'), 'participant', 'active', t.profile('owner'), 'staff restored access')$$);
select t.is('requester', $$select public.get_my_course_access_state('access-gate-auto-course-access-gate-auto-course-test')::text$$,
  'active', 'only course staff restore a participant they revoked');
rollback to savepoint revocation_sources;

-- Every lapse is recorded, also when the participant returned and lapses again.
savepoint second_lapse;
select t.act('requester', $$select public.request_course_access('access-gate-auto-course-access-gate-auto-course-test', 'back in the organization')$$);
select t.act('owner', $$select public.approve_course_access_requests('access-gate-auto-course-access-gate-auto-course-test', null)$$);
select t.act('ainigma_maintenance',
  $$select private.record_external_course_access_invitation(
    t.id('auto_course_id'), t.id('requester_profile_id'), 'external_user_id', '97000001', '98000004'
  )$$);
select t.act('ainigma_maintenance',
  $$select private.confirm_external_course_access(
    t.id('auto_course_id'), t.id('requester_profile_id'), '88000002',
    'access-gate-auto-course-test-org', '98000004', '97000001', 'requester-test'
  )$$);
select t.is('requester', $$select public.get_my_course_access_state('access-gate-auto-course-access-gate-auto-course-test')::text$$,
  'active', 'a new approved request restores a participant the GitHub group dropped');
-- Three complete snapshots without the participant, one call each.
select t.act('ainigma_external_provisioning_worker',
  $$select private.record_external_course_access_membership_absence(t.id('auto_course_id'), t.id('requester_profile_id'))
  from generate_series(1, 3)$$);
select t.is('requester', $$select public.get_my_course_access_state('access-gate-auto-course-access-gate-auto-course-test')::text$$,
  'requestable', 'a second GitHub lapse ends the restored access again');
select t.row_count('private.course_membership_events', jsonb_build_object('course_id', t.id('auto_course_id'),
    'profile_id', t.id('requester_profile_id'), 'new_status', 'revoked'),
  2, 'a second GitHub lapse is recorded as its own revocation');
rollback to savepoint second_lapse;

-- Course-staff-managed allowlist entries are offering-scoped and can approve matching
-- pending requests when allowlist_auto is enabled. A participant cannot mutate it.

select t.denied('requester',
  $$select public.add_course_roster_allowlist_entry(
    'access-gate-auto-course-access-gate-auto-course-test', 'external_user_id', '97000001'
  )$$,
  'PT404', 'course_not_found', 'a participant cannot modify an offering allowlist');
select t.act('ainigma_maintenance',
  $$insert into private.course_access_requests (
    course_id, requester_profile_id, reason, status, decision_source
  )
  values (
    t.id('auto_course_id'), t.id('requester_profile_id'), 'pending before owner allowlist update',
    'pending', 'owner'
  )$$);
select t.remember('allowlist_pending_request_id',
  (
    select request_row.id::text
    from private.course_access_requests as request_row
    where request_row.reason = 'pending before owner allowlist update'
  ));
select t.remember('allowlist_result',
  t.value('owner', $$select public.add_course_roster_allowlist_entry(
      'access-gate-auto-course-access-gate-auto-course-test',
      (
        select request_args.identifier_kind
        from jsonb_to_record('{"identifier_kind":"external_user_id"}'::jsonb)
          as request_args(identifier_kind public.course_roster_identifier_kind)
      ),
      '97000001'
    )::text$$));
select t.is('owner',
  $$select t.ref('allowlist_result')::jsonb->>'auto_approved_request_count'$$, '1',
  'an owner allowlist update auto-approves a matching pending request');
select extensions.is(
  (select jsonb_build_object('status', request_row.status::text, 'decision_source', request_row.decision_source::text)
  from private.course_access_requests request_row
  where request_row.id = t.id('allowlist_pending_request_id')),
  jsonb_build_object('status', 'approved', 'decision_source', 'allowlist'),
  'the matching pending request becomes approved; the automatic decision is recorded as allowlist-sourced');
select extensions.is(
  (select access_row.state::text
  from private.external_course_access access_row
  where access_row.access_request_id = t.id('allowlist_pending_request_id')),
  'not_started', 'automatic approval starts the external access workflow');
select extensions.is(
  (select count(*)::bigint
  from private.course_roster_allowlist allowlist
  where allowlist.course_id = t.id('auto_course_id')
    and allowlist.identifier_kind::text = 'external_user_id'
    and allowlist.identifier_issuer = 'github'
    and allowlist.identifier_scheme_version = 1
    and allowlist.normalized_identifier_value = '97000001'
    and allowlist.status = 'active'),
  1::bigint, 'repeating an allowlist add remains idempotent');
with mismatched_request as (
  insert into private.course_access_requests (
    course_id,
    requester_profile_id,
    status,
    decision_source,
    decided_at
  )
  values (
    t.id('auto_course_id'),
    t.id('requester_profile_id'),
    'approved',
    'allowlist',
    clock_timestamp()
  )
  returning id
)
select t.remember('mismatched_request_id', (select id::text from mismatched_request));

select extensions.throws_ok(
  $$
    update private.external_course_access as access_row
    set access_request_id = t.id('mismatched_request_id')
    where access_row.course_id = t.id('course_id')
      and access_row.profile_id = t.id('requester_profile_id')
  $$,
  '23503', null, 'GitHub access cannot reference a request for another course');

update public.courses
set status = 'archived'
where id = t.id('course_id');
select extensions.throws_ok(
  $$select private.confirm_external_course_access(
    t.id('course_id'), t.id('requester_profile_id'), '88000001', 'access-gate-course-test-org',
    '98000001', '97000001', 'requester-renamed'
  )$$,
  '55000', 'course_offering_not_reconcilable',
  'archived offerings reject late GitHub membership confirmation');
select extensions.is(
  (select count(*)::bigint
  from private.list_external_course_access_to_reconcile()
  where course_id = t.id('course_id')),
  0::bigint, 'archived offerings stop GitHub membership reconciliation');

-- People of course A whose access staff closed are told so, not invited to ask.
select t.is('revokedParticipant', $$select public.get_my_course_access_state(t.offering('a'))::text$$,
  'revoked', 'a participant staff revoked sees that their access was revoked');
select t.denied('revokedParticipant', $$select public.request_course_access(t.offering('a'), 'again')$$,
  'PT403', 'course_membership_revoked', 'a participant staff revoked cannot request access again');
select t.is('suspendedParticipant', $$select public.get_my_course_access_state(t.offering('a'))::text$$,
  'suspended', 'a suspended participant sees that their access is suspended');
select t.denied('suspendedParticipant', $$select public.request_course_access(t.offering('a'), 'again')$$,
  'PT403', 'course_membership_suspended', 'a suspended participant cannot request access again');
select t.is('emptyParticipant', $$select public.get_my_course_access_state(t.offering('a'))::text$$,
  'requestable', 'a person without membership or request may ask for access');
select t.act('emptyParticipant', $$select public.request_course_access(t.offering('a'), 'state probe')$$);
select t.is('emptyParticipant', $$select public.get_my_course_access_state(t.offering('a'))::text$$,
  'pending', 'an open request shows as pending');
select t.act('owner', $$select public.set_course_enrollment_mode(t.offering('b'), 'closed')$$);
select t.is('emptyParticipant', $$select public.get_my_course_access_state(t.offering('b'))::text$$,
  'enrollment_closed', 'an offering that takes no requests says so');
select t.is('memberCourseB', $$select public.get_my_course_access_state(t.offering('b'))::text$$,
  'active', 'closing enrollment leaves members active');
select t.is('memberCourseB', $$select public.request_course_access(t.offering('b'), null)->>'state'$$,
  'active', 'a member asking again after enrollment closed is told they are active');

select extensions.finish();
rollback;