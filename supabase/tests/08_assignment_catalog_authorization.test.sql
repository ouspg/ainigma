begin;
\ir fixtures/toolkit.sql

select extensions.plan(23);

select extensions.ok(
  exists (
    select 1
    from pg_constraint
    where conrelid = 'private.assignments'::regclass
      and conname = 'assignments_release_mapping_fkey'
  ),
  'offering assignments require an exact release mapping');

select extensions.throws_ok(
  $$select '1.2'::private.assignment_semver$$, '23514', null,
  'assignment versions require exact three-component SemVer');
select t.remember('definition_id',
  t.value('ainigma_publisher', $$select private.register_assignment_definition((t.course('a')).definition_key, 'shellcode-one')::text$$));
select t.remember('version_id',
  t.value('ainigma_publisher', $$select private.register_assignment_version(
      t.id('definition_id'), '1.0.0', 'instance', 5, 1,
      array['instance:provision']::private.assignment_capability[],
      '{"executor":"ctf-tcp-v1"}'::jsonb, repeat('c', 64)
    )::text$$));
select t.is('ainigma_publisher',
  $$select t.ref('definition_id') <> ''$$, true,
  'publisher registration returns a stable assignment definition identity');
select t.is('ainigma_publisher',
  $$select t.ref('version_id') <> ''$$, true,
  'publisher registration returns a stable assignment version identity');
select t.remember('subpart_id',
  t.value('ainigma_publisher', $$select private.register_assignment_version_subpart(
      t.id('version_id'), 'answer', 'generated_answer', 5, true, 'trim-v1', 'generated', 128
    )::text$$));
select t.is('ainigma_publisher',
  $$select t.ref('subpart_id') <> ''$$, true,
  'publisher registration returns a stable subpart identity');

select t.denied('ainigma_publisher',
  $$select private.register_assignment_version_subpart(
    t.id('version_id'), 'shared', 'shared_answer', 1, true, 'exact-v1', 'shared', 128
  )$$,
  '23514', null, 'shared answers cannot receive positive points');
select t.denied('ainigma_publisher',
  $$select private.register_assignment_version_subpart(
    t.id('version_id'), 'bookmark', 'bookmark', 0, true, 'exact-v1', null, null
  )$$,
  '23514', null, 'bookmark subparts cannot carry answer-verification metadata');

select t.is('ainigma_publisher',
  $$select private.publish_course_release_assignments(
    t.release_id('a'),
    jsonb_build_array(jsonb_build_object(
      'assignment_key', 'shellcode-one', 'assignment_version', '1.0.0'
    ))
  )$$,
  1, 'publisher maps one exact assignment version into a release');
select t.is('ainigma_publisher',
  $$select private.publish_course_release_assignments(
    t.release_id('a'),
    jsonb_build_array(jsonb_build_object(
      'assignment_key', 'shellcode-one', 'assignment_version', '1.0.0'
    ))
  )$$,
  0, 'release mapping retries are idempotent');

select t.denied('ainigma_publisher',
  $$select private.register_assignment_version(
    t.id('definition_id'), '1.0.0', 'artifact', 5, 1,
    array['instance:provision']::private.assignment_capability[],
    '{"executor":"ctf-tcp-v1"}'::jsonb, repeat('c', 64)
  )$$,
  'PT409', 'assignment_version_metadata_mismatch',
  'a version retry with different backend metadata is rejected');

select t.is('ainigma_publisher',
  $$select private.publish_course_offering_assignments(
    t.offering('a'),
    jsonb_build_array(jsonb_build_object(
      'assignment_key', 'shellcode-one', 'group_key', 'week-1', 'submission_deadline',
      '2099-01-01T00:00:00Z'
    ))
  )$$,
  1, 'publisher publishes an offering-specific assignment identity');
select t.is('ainigma_publisher',
  $$select private.publish_course_offering_assignments(
    t.offering('a'),
    jsonb_build_array(jsonb_build_object(
      'assignment_key', 'shellcode-one', 'group_key', 'week-1', 'submission_deadline',
      '2099-01-01T00:00:00Z'
    ))
  )$$,
  0, 'offering publication retries are idempotent');
select t.remember('owner_profile_id', t.profile('owner')::text);
select t.remember('member_a_profile_id', t.profile('memberCourseA')::text);
select t.remember('member_b_profile_id', t.profile('memberCourseB')::text);
select t.act('ainigma_maintenance',
  $$select private.branch_course_offering(
    'test-course-a-second-local', t.release_id('a'), 'TEST-A2', t.id('owner_profile_id')
  )$$);
select t.remember('second_offering_count',
  t.value('ainigma_publisher', $$select private.publish_course_offering_assignments(
      'test-course-a-test-course-a-second-local',
      jsonb_build_array(jsonb_build_object(
        'assignment_key', 'shellcode-one', 'group_key', 'week-1', 'submission_deadline',
        '2099-01-01T00:00:00Z'
      ))
    )::text$$));
select extensions.is(
  t.ref('second_offering_count')::integer, 1,
  'the same definition can be offered in a separate offering');
select t.row_count('private.assignments',
  jsonb_build_object('assignment_definition_id', t.id('definition_id')), 2,
  'reused definitions keep offering-specific assignment identities');
select t.remember('global_event_id',
  t.value('owner', $$select event_id::text
  from public.extend_assignment_group_deadline(
    t.offering('a'), 'week-1', '2099-01-02T00:00:00Z', 'global extension', 'owner-global-1'
  )$$));
select t.is('owner',
  $$select t.ref('global_event_id') <> ''$$, true,
  'an authorized owner can create an audited global extension');
select t.is('owner',
  $$select event_id::text
  from public.extend_assignment_group_deadline(
    t.offering('a'), 'week-1', '2099-01-02T00:00:00Z', 'global extension', 'owner-global-1'
  )$$,
  t.ref('global_event_id'), 'a matching deadline-extension replay returns the original event');
select t.row_count(
  'private.assignment_group_deadline_events',
  jsonb_build_object('idempotency_key', 'owner-global-1'), 1,
  'a deadline-extension replay creates no second audit event');
select t.denied('owner',
  $$select * from public.extend_assignment_group_deadline(
    t.offering('a'), 'week-1', '2099-01-03T00:00:00Z', 'different input', 'owner-global-1'
  )$$,
  'PT409', 'deadline_extension_idempotency_conflict',
  'reusing a deadline-extension key with different input is rejected');
select t.is('instructor',
  $$select effective_deadline
  from public.extend_assignment_group_deadline(
    t.offering('a'), 'week-1', '2099-01-04T00:00:00Z', 'participant extension', 'instructor-participant-1',
    t.id('member_a_profile_id')
  )$$,
  '2099-01-04T00:00:00Z'::timestamptz,
  'an instructor can extend an active participant in the same offering');
select t.denied('instructor',
  $$select * from public.extend_assignment_group_deadline(
      t.offering('a'), 'week-1', '2099-01-05T00:00:00Z', 'wrong offering target',
      'instructor-cross-offering-1', t.id('member_b_profile_id')
  )$$,
  'PT404', 'course_not_found', 'staff cannot extend a profile outside the offering');
select t.denied('memberCourseA',
  $$select * from public.extend_assignment_group_deadline(
    t.offering('a'), 'week-1', '2099-01-05T00:00:00Z', 'participant attempt', 'participant-extension-1'
  )$$,
  'PT404', 'course_not_found', 'participants cannot call staff deadline extension RPCs');
select t.remember('course_id', t.course_id('a')::text);
select t.act('ainigma_maintenance',
  $$select private.transition_course_membership(
    t.id('course_id'), t.id('member_a_profile_id'), 'participant', 'revoked', t.id('owner_profile_id'),
    'assignment deadline security test'
  )$$);
select t.denied('instructor',
  $$select * from public.extend_assignment_group_deadline(
      t.offering('a'), 'week-1', '2099-01-06T00:00:00Z', 'revoked target', 'instructor-revoked-1',
      t.id('member_a_profile_id')
  )$$,
  'PT404', 'course_not_found', 'staff cannot extend a revoked participant');
select extensions.throws_ok(
  $$update private.assignment_group_deadline_events set reason = 'tampered'$$, '55000', null,
  'deadline extension audit events are append-only');
select * from extensions.finish();
rollback;