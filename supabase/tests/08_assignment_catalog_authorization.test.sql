begin;
\ir fixtures/seed_identities.inc

create extension if not exists pgtap with schema extensions;
grant usage on schema extensions to ainigma_function_owner, ainigma_maintenance, ainigma_publisher;
grant ainigma_maintenance to postgres;

select extensions.plan(42);

select extensions.has_table('private', 'assignment_definitions', 'assignment definitions table exists');
select extensions.has_table('private', 'assignment_versions', 'assignment versions table exists');
select extensions.has_table('private', 'assignment_version_subparts', 'assignment version subparts table exists');
select extensions.has_table('private', 'course_release_assignments', 'course release assignment mappings table exists');
select extensions.has_table('private', 'assignment_groups', 'assignment groups table exists');
select extensions.has_table('private', 'assignments', 'offering assignments table exists');
select extensions.has_table('private', 'worker_hosts', 'worker host registration table exists');

select extensions.ok(
  (select relrowsecurity from pg_class where oid = 'private.assignment_definitions'::regclass),
  'assignment definitions have RLS enabled'
);
select extensions.ok(
  (select relforcerowsecurity from pg_class where oid = 'private.assignment_definitions'::regclass),
  'assignment definitions force RLS'
);
select extensions.ok(
  (select relrowsecurity from pg_class where oid = 'private.assignments'::regclass),
  'offering assignments have RLS enabled'
);
select extensions.ok(
  (select relforcerowsecurity from pg_class where oid = 'private.assignments'::regclass),
  'offering assignments force RLS'
);

select extensions.ok(
  not has_table_privilege('authenticated', 'private.assignment_definitions', 'SELECT'),
  'browser roles cannot read assignment definitions directly'
);
select extensions.ok(
  not has_table_privilege('ainigma_publisher', 'private.assignment_versions', 'INSERT'),
  'publisher role receives catalog authority only through RPCs'
);
select extensions.ok(
  has_function_privilege('ainigma_publisher', 'private.register_assignment_definition(text,text)', 'EXECUTE'),
  'publisher can register assignment definitions'
);
select extensions.ok(
  not has_function_privilege('authenticated', 'private.register_assignment_definition(text,text)', 'EXECUTE'),
  'browser cannot register assignment definitions'
);
select extensions.ok(
  has_function_privilege('authenticated', 'public.extend_assignment_group_deadline(text,text,timestamptz,text,text,uuid)', 'EXECUTE'),
  'authenticated callers can use the staff deadline RPC boundary'
);
select extensions.ok(
  not has_function_privilege('anon', 'public.extend_assignment_group_deadline(text,text,timestamptz,text,text,uuid)', 'EXECUTE'),
  'anonymous callers cannot use the staff deadline RPC boundary'
);
select extensions.ok(
  has_function_privilege('ainigma_instance_worker', 'private.start_worker_process(uuid)', 'EXECUTE'),
  'instance capability role can start only its process-registration RPC'
);
select extensions.ok(
  not has_table_privilege('ainigma_instance_worker', 'private.worker_hosts', 'SELECT'),
  'instance capability role cannot read worker registration tables directly'
);
select extensions.ok(
  exists (
    select 1
    from pg_constraint
    where conrelid = 'private.assignments'::regclass
      and conname = 'assignments_release_mapping_fkey'
  ),
  'offering assignments require an exact release mapping'
);

select extensions.throws_ok(
  $$select '1.2'::private.assignment_semver$$,
  '23514',
  null,
  'assignment versions require exact three-component SemVer'
);

set local role ainigma_publisher;
select set_config(
  'ainigma_assignment_test.definition_id',
  private.register_assignment_definition('test-course-a', 'shellcode-one')::text,
  true
);
select set_config(
  'ainigma_assignment_test.version_id',
  private.register_assignment_version(
    current_setting('ainigma_assignment_test.definition_id')::uuid,
    '1.0.0',
    'instance',
    5,
    1,
    array['instance:provision']::private.assignment_capability[],
    '{"executor":"ctf-tcp-v1"}'::jsonb,
    repeat('c', 64)
  )::text,
  true
);
select extensions.ok(
  current_setting('ainigma_assignment_test.definition_id') <> '',
  'publisher registration returns a stable assignment definition identity'
);
select extensions.ok(
  current_setting('ainigma_assignment_test.version_id') <> '',
  'publisher registration returns a stable assignment version identity'
);
select set_config(
  'ainigma_assignment_test.subpart_id',
  private.register_assignment_version_subpart(
    current_setting('ainigma_assignment_test.version_id')::uuid,
    'answer',
    'learner_answer',
    5,
    true,
    'trim-v1',
    'generated',
    128
  )::text,
  true
);
select extensions.ok(
  current_setting('ainigma_assignment_test.subpart_id') <> '',
  'publisher registration returns a stable subpart identity'
);

select extensions.throws_ok(
  $$select private.register_assignment_version_subpart(
    current_setting('ainigma_assignment_test.version_id')::uuid,
    'shared', 'shared_answer', 1, true, 'exact-v1', 'shared', 128
  )$$,
  '23514',
  null,
  'shared answers cannot receive positive points'
);
select extensions.throws_ok(
  $$select private.register_assignment_version_subpart(
    current_setting('ainigma_assignment_test.version_id')::uuid,
    'bookmark', 'bookmark', 0, true, 'exact-v1', null, null
  )$$,
  '23514',
  null,
  'bookmark subparts cannot carry answer-verification metadata'
);

select extensions.is(
  private.publish_course_release_assignments(
    pg_temp.test_course_release_id('test-course-a-local'),
    jsonb_build_array(jsonb_build_object(
      'assignment_key', 'shellcode-one',
      'assignment_version', '1.0.0'
    ))
  ),
  1,
  'publisher maps one exact assignment version into a release'
);
select extensions.is(
  private.publish_course_release_assignments(
    pg_temp.test_course_release_id('test-course-a-local'),
    jsonb_build_array(jsonb_build_object(
      'assignment_key', 'shellcode-one',
      'assignment_version', '1.0.0'
    ))
  ),
  0,
  'release mapping retries are idempotent'
);

select extensions.throws_ok(
  $$select private.register_assignment_version(
    current_setting('ainigma_assignment_test.definition_id')::uuid,
    '1.0.0', 'artifact', 5, 1, array['instance:provision']::private.assignment_capability[],
    '{"executor":"ctf-tcp-v1"}'::jsonb, repeat('c', 64)
  )$$,
  'PT409',
  'assignment_version_metadata_mismatch',
  'a version retry with different backend metadata is rejected'
);

select extensions.is(
  private.publish_course_offering_assignments(
    'test-course-a-test-course-a-local',
    jsonb_build_array(jsonb_build_object(
      'assignment_key', 'shellcode-one',
      'group_key', 'week-1',
      'submission_deadline', '2099-01-01T00:00:00Z'
    ))
  ),
  1,
  'publisher publishes an offering-specific assignment identity'
);
select extensions.is(
  private.publish_course_offering_assignments(
    'test-course-a-test-course-a-local',
    jsonb_build_array(jsonb_build_object(
      'assignment_key', 'shellcode-one',
      'group_key', 'week-1',
      'submission_deadline', '2099-01-01T00:00:00Z'
    ))
  ),
  0,
  'offering publication retries are idempotent'
);

select pg_temp.test_reset_authentication();
select set_config(
  'ainigma_assignment_test.owner_profile_id',
  (select link.profile_id::text from private.auth_user_links as link where link.auth_user_id = pg_temp.test_auth_user_id('owner')),
  true
);
select set_config(
  'ainigma_assignment_test.member_a_profile_id',
  (select link.profile_id::text from private.auth_user_links as link where link.auth_user_id = pg_temp.test_auth_user_id('memberCourseA')),
  true
);
select set_config(
  'ainigma_assignment_test.member_b_profile_id',
  (select link.profile_id::text from private.auth_user_links as link where link.auth_user_id = pg_temp.test_auth_user_id('memberCourseB')),
  true
);
set role ainigma_maintenance;
select private.branch_course_offering(
  'test-course-a-second-local',
  pg_temp.test_course_release_id('test-course-a-local'),
  'TEST-A2',
  current_setting('ainigma_assignment_test.owner_profile_id')::uuid
);
select pg_temp.test_reset_authentication();
set local role ainigma_publisher;
select set_config(
  'ainigma_assignment_test.second_offering_count',
  private.publish_course_offering_assignments(
    'test-course-a-test-course-a-second-local',
    jsonb_build_array(jsonb_build_object(
      'assignment_key', 'shellcode-one',
      'group_key', 'week-1',
      'submission_deadline', '2099-01-01T00:00:00Z'
    ))
  )::text,
  true
);
select pg_temp.test_reset_authentication();
select extensions.is(
  current_setting('ainigma_assignment_test.second_offering_count')::integer,
  1,
  'the same definition can be offered in a separate offering'
);
select extensions.is(
  (
    select count(*)::integer
    from private.assignments as assignment
    where assignment.assignment_definition_id = current_setting('ainigma_assignment_test.definition_id')::uuid
  ),
  2,
  'reused definitions keep offering-specific assignment identities'
);

select pg_temp.test_authenticate_as(pg_temp.test_auth_user_id('owner'));
select set_config(
  'ainigma_assignment_test.global_event_id',
  (
    select event_id::text
    from public.extend_assignment_group_deadline(
      'test-course-a-test-course-a-local', 'week-1', '2099-01-02T00:00:00Z',
      'global extension', 'owner-global-1'
    )
  ),
  true
);
select extensions.ok(
  current_setting('ainigma_assignment_test.global_event_id') <> '',
  'an authorized owner can create an audited global extension'
);
select extensions.is(
  (
    select event_id::text
    from public.extend_assignment_group_deadline(
      'test-course-a-test-course-a-local', 'week-1', '2099-01-02T00:00:00Z',
      'global extension', 'owner-global-1'
    )
  ),
  current_setting('ainigma_assignment_test.global_event_id'),
  'a matching deadline-extension replay returns the original event'
);
select pg_temp.test_reset_authentication();
select extensions.is(
  (
    select count(*)::integer
    from private.assignment_group_deadline_events as event_row
    where event_row.idempotency_key = 'owner-global-1'
  ),
  1,
  'a deadline-extension replay creates no second audit event'
);
select pg_temp.test_authenticate_as(pg_temp.test_auth_user_id('owner'));
select extensions.throws_ok(
  $$select * from public.extend_assignment_group_deadline(
    'test-course-a-test-course-a-local', 'week-1', '2099-01-03T00:00:00Z',
    'different input', 'owner-global-1'
  )$$,
  'PT409',
  'deadline_extension_idempotency_conflict',
  'reusing a deadline-extension key with different input is rejected'
);

select pg_temp.test_authenticate_as(pg_temp.test_auth_user_id('instructor'));
select extensions.is(
  (
    select effective_deadline
    from public.extend_assignment_group_deadline(
      'test-course-a-test-course-a-local', 'week-1', '2099-01-04T00:00:00Z',
      'learner extension', 'instructor-learner-1',
      current_setting('ainigma_assignment_test.member_a_profile_id')::uuid
    )
  ),
  '2099-01-04T00:00:00Z'::timestamptz,
  'an instructor can extend an active learner in the same offering'
);
select extensions.throws_ok(
  $$select * from public.extend_assignment_group_deadline(
      'test-course-a-test-course-a-local', 'week-1', '2099-01-05T00:00:00Z',
      'wrong offering target', 'instructor-cross-offering-1',
      current_setting('ainigma_assignment_test.member_b_profile_id')::uuid
  )$$,
  'PT404',
  'course_not_found',
  'staff cannot extend a profile outside the offering'
);

select pg_temp.test_authenticate_as(pg_temp.test_auth_user_id('memberCourseA'));
select extensions.throws_ok(
  $$select * from public.extend_assignment_group_deadline(
    'test-course-a-test-course-a-local', 'week-1', '2099-01-05T00:00:00Z',
    'learner attempt', 'learner-extension-1'
  )$$,
  'PT404',
  'course_not_found',
  'learners cannot call staff deadline extension RPCs'
);

select pg_temp.test_reset_authentication();
select set_config(
  'ainigma_assignment_test.course_id',
  (select course.id::text from public.courses as course where course.offering_key = 'test-course-a-local'),
  true
);
set role ainigma_maintenance;
select private.transition_course_membership(
  current_setting('ainigma_assignment_test.course_id')::uuid,
  current_setting('ainigma_assignment_test.member_a_profile_id')::uuid,
  'learner',
  'revoked',
  current_setting('ainigma_assignment_test.owner_profile_id')::uuid,
  'assignment deadline security test'
);
select pg_temp.test_authenticate_as(pg_temp.test_auth_user_id('instructor'));
select extensions.throws_ok(
  $$select * from public.extend_assignment_group_deadline(
      'test-course-a-test-course-a-local', 'week-1', '2099-01-06T00:00:00Z',
      'revoked target', 'instructor-revoked-1',
      current_setting('ainigma_assignment_test.member_a_profile_id')::uuid
  )$$,
  'PT404',
  'course_not_found',
  'staff cannot extend a revoked learner'
);

select pg_temp.test_reset_authentication();
select extensions.throws_ok(
  $$update private.assignment_group_deadline_events set reason = 'tampered'$$,
  '55000',
  null,
  'deadline extension audit events are append-only'
);
select * from extensions.finish();
rollback;
