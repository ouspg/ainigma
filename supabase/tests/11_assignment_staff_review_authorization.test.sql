begin;
\ir fixtures/table_security.sql
\ir fixtures/seed_identities.sql
\ir fixtures/assignment_catalog.sql

create extension if not exists pgtap with schema extensions;
grant usage on schema extensions to ainigma_function_owner, ainigma_maintenance, ainigma_publisher;
grant ainigma_maintenance to postgres;

select extensions.plan(25);

select extensions.ok(
  pg_temp.test_rpc_grants(
    ('authenticated', 'public.list_course_assignment_grades(text, text, bigint, integer)', true),
    ('authenticated', 'public.list_course_assignment_submissions(text, text, timestamptz, uuid, integer)', true)
  ),
  'authenticated callers receive the staff review RPC surface'
);
select extensions.ok(
  pg_temp.test_rpc_grants(
    ('anon', 'public.list_course_assignment_grades(text, text, bigint, integer)', false),
    ('service_role', 'public.list_course_assignment_submissions(text, text, timestamptz, uuid, integer)', false),
    ('ainigma_artifact_builder', 'public.list_course_assignment_grades(text, text, bigint, integer)', false)
  ),
  'anonymous, service, and capability roles cannot call staff review RPCs'
);
select extensions.ok(
  pg_temp.test_table_privileges_absent(
    'authenticated',
    array[
      'private.assignment_submissions',
      'private.assignment_submission_answers',
      'private.assignment_grading_events'
    ]::regclass[],
    'SELECT'
  ),
  'staff review remains an RPC-only read boundary'
);
select extensions.ok(
  pg_get_function_result(
    'public.list_course_assignment_grades(text, text, bigint, integer)'::regprocedure
  ) not ilike '%submitted_answer%'
    and pg_get_function_result(
      'public.list_course_assignment_submissions(text, text, timestamptz, uuid, integer)'::regprocedure
    ) not ilike '%submitted_answer%'
    and pg_get_function_result(
      'public.list_course_assignment_submissions(text, text, timestamptz, uuid, integer)'::regprocedure
    ) not ilike '%verifier%',
  'staff review result types contain no raw answer or verifier fields'
);

select set_config(
  'ainigma_staff_test.vault_secret_id',
  vault.create_secret(
    'staff-review-test-pepper',
    'ainigma-staff-review-test',
    'temporary test secret',
    null
  )::text,
  true
);
set local role ainigma_maintenance;
select set_config(
  'ainigma_staff_test.pepper_key_id',
  private.register_assignment_verifier_pepper(
    current_setting('ainigma_staff_test.vault_secret_id')::uuid
  )::text,
  true
);
select pg_temp.test_reset_authentication();

set local role ainigma_publisher;
select
  set_config('ainigma_staff_test.definition_id', fixture.definition_id::text, true),
  set_config('ainigma_staff_test.version_id', fixture.version_id::text, true)
from pg_temp.test_register_assignment_fixture('staff-review-one') as fixture;
select set_config(
  'ainigma_staff_test.subpart_id',
  pg_temp.test_register_subpart_fixture(
    'staff-review-one', 'answer',
    current_setting('ainigma_staff_test.version_id')::uuid
  )::text,
  true
);
select set_config(
  'ainigma_staff_test.verifier_id',
  pg_temp.test_register_shared_verifier_fixture(
    'staff-review-one', 'answer',
    current_setting('ainigma_staff_test.version_id')::uuid,
    current_setting('ainigma_staff_test.pepper_key_id')::uuid
  )::text,
  true
);
select extensions.ok(
  current_setting('ainigma_staff_test.definition_id') <> ''
    and current_setting('ainigma_staff_test.version_id') <> ''
    and current_setting('ainigma_staff_test.subpart_id') <> ''
    and current_setting('ainigma_staff_test.verifier_id') <> '',
  'publisher creates the staff-review fixture without exposing expected answers'
);
select extensions.is(
  private.publish_course_release_assignments(
    pg_temp.test_course_release_id('test-course-a', 'test-course-a-local'),
    (pg_temp.test_fixture_manifests(array['staff-review-one'])).release
  ),
  1,
  'staff-review version is pinned into the course release'
);
select pg_temp.test_reset_authentication();
set local role ainigma_publisher;
select extensions.is(
  private.publish_course_offering_assignments(
    'test-course-a-test-course-a-local',
    (pg_temp.test_fixture_manifests(array['staff-review-one'])).offering
  ),
  1,
  'staff-review assignment is published into one offering'
);
select pg_temp.test_reset_authentication();

select set_config(
  'ainigma_staff_test.assignment_id',
  pg_temp.test_assignment_id('test-course-a', 'test-course-a-local', 'staff-review-one')::text,
  true
);
select set_config(
  'ainigma_staff_test.course_id',
  pg_temp.test_course_id('test-course-a', 'test-course-a-local')::text,
  true
);
select set_config(
  'ainigma_staff_test.learner_profile_id',
  pg_temp.test_profile_id('memberCourseA')::text,
  true
);
select set_config(
  'ainigma_staff_test.owner_profile_id',
  pg_temp.test_profile_id('owner')::text,
  true
);
select set_config(
  'ainigma_staff_test.instructor_profile_id',
  pg_temp.test_profile_id('instructor')::text,
  true
);

select pg_temp.test_authenticate_as(pg_temp.test_auth_user_id('memberCourseA'));
select public.request_assignment_generation(
  current_setting('ainigma_staff_test.assignment_id')::uuid,
  '1.0.0',
  'staff-generation-1'
);
select extensions.is(
  (
    select verdict
    from public.submit_assignment_answer(
      current_setting('ainigma_staff_test.assignment_id')::uuid,
      'wrong-answer',
      'staff-submission-wrong',
      'answer'
    )
  ),
  'incorrect',
  'staff review fixture records an incorrect attempt'
);
select extensions.is(
  (
    select verdict
    from public.submit_assignment_answer(
      current_setting('ainigma_staff_test.assignment_id')::uuid,
      ' letmein ',
      'staff-submission-correct',
      'answer'
    )
  ),
  'correct',
  'staff review fixture records a successful attempt'
);
select pg_temp.test_reset_authentication();
select set_config(
  'ainigma_staff_test.award_event_id',
  (
    select source_grading_event_id::text
    from private.assignment_subpart_progress
    where assignment_id = current_setting('ainigma_staff_test.assignment_id')::uuid
  ),
  true
);

select pg_temp.test_authenticate_as(pg_temp.test_auth_user_id('owner'));
select extensions.is(
  (
    select count(*)::integer
    from public.list_course_assignment_grades(
      'test-course-a-test-course-a-local',
      'staff-review-one',
      null,
      10
    )
  ),
  1,
  'course owner can review one verified subpart in the offering'
);
select extensions.is(
  (
    select earned_points_numerator || '/' || earned_points_denominator
    from public.list_course_assignment_grades(
      'test-course-a-test-course-a-local',
      'staff-review-one',
      null,
      10
    )
  ),
  '5/1',
  'staff grade review reports points from immutable subparts'
);
select extensions.is(
  (
    select profile_id
    from public.list_course_assignment_grades(
      'test-course-a-test-course-a-local',
      'staff-review-one',
      null,
      10
    )
  ),
  current_setting('ainigma_staff_test.learner_profile_id')::uuid,
  'staff grade review identifies the learner from trusted membership data'
);
select extensions.is(
  (
    select grading_event_id
    from public.list_course_assignment_grades(
      'test-course-a-test-course-a-local',
      'staff-review-one',
      null,
      10
    )
  ),
  current_setting('ainigma_staff_test.award_event_id')::bigint,
  'grade review exposes an audited event cursor'
);
select extensions.is(
  (
    select count(*)::integer
    from public.list_course_assignment_grades(
      'test-course-a-test-course-a-local',
      'staff-review-one',
      current_setting('ainigma_staff_test.award_event_id')::bigint,
      10
    )
  ),
  0,
  'grade review cursor excludes the already returned event'
);
select extensions.throws_ok(
  $$select * from public.list_course_assignment_grades(
    'test-course-a-test-course-a-local', null, null, 101
  )$$,
  'PT400',
  'invalid_page_limit',
  'staff grade review enforces a bounded page size'
);
select extensions.is(
  (
    select count(*)::integer
    from public.list_course_assignment_submissions(
      'test-course-a-test-course-a-local',
      'staff-review-one',
      null,
      null,
      10
    )
  ),
  2,
  'course owner can review all immutable submission verdicts'
);
select extensions.is(
  (
    select verdict
    from public.list_course_assignment_submissions(
      'test-course-a-test-course-a-local',
      'staff-review-one',
      null,
      null,
      1
    )
  ),
  'correct',
  'submission review orders newest attempts first'
);
select set_config(
  'ainigma_staff_test.latest_submitted_at',
  (
    select submitted_at::text
    from public.list_course_assignment_submissions(
      'test-course-a-test-course-a-local',
      'staff-review-one',
      null,
      null,
      1
    )
  ),
  true
);
select set_config(
  'ainigma_staff_test.latest_submission_id',
  (
    select submission_id::text
    from public.list_course_assignment_submissions(
      'test-course-a-test-course-a-local',
      'staff-review-one',
      null,
      null,
      1
    )
  ),
  true
);
select extensions.is(
  (
    select count(*)::integer
    from public.list_course_assignment_submissions(
      'test-course-a-test-course-a-local',
      'staff-review-one',
      current_setting('ainigma_staff_test.latest_submitted_at')::timestamptz,
      current_setting('ainigma_staff_test.latest_submission_id')::uuid,
      10
    )
  ),
  1,
  'submission review cursor returns the next older verdict only'
);
select extensions.throws_ok(
  $$select * from public.list_course_assignment_submissions(
    'test-course-a-test-course-a-local', null, null, null, 0
  )$$,
  'PT400',
  'invalid_page_limit',
  'staff submission review enforces a bounded page size'
);

select pg_temp.test_authenticate_as(pg_temp.test_auth_user_id('instructor'));
select extensions.is(
  (
    select count(*)::integer
    from public.list_course_assignment_grades(
      'test-course-a-test-course-a-local',
      'staff-review-one',
      null,
      10
    )
  ),
  1,
  'an instructor can review grades in the same offering'
);
select extensions.is(
  (
    select count(*)::integer
    from public.list_course_assignment_submissions(
      'test-course-a-test-course-a-local',
      'staff-review-one',
      null,
      null,
      10
    )
  ),
  2,
  'an instructor can review submissions in the same offering'
);

select pg_temp.test_authenticate_as(pg_temp.test_auth_user_id('memberCourseA'));
select extensions.throws_ok(
  $$select * from public.list_course_assignment_grades(
    'test-course-a-test-course-a-local', 'staff-review-one', null, 10
  )$$,
  'PT404',
  'course_not_found',
  'learners cannot use the staff grade review boundary'
);
select extensions.throws_ok(
  $$select * from public.list_course_assignment_submissions(
    'test-course-a-test-course-a-local', 'staff-review-one', null, null, 10
  )$$,
  'PT404',
  'course_not_found',
  'learners cannot use the staff submission review boundary'
);
select pg_temp.test_authenticate_as(pg_temp.test_auth_user_id('memberCourseB'));
select extensions.throws_ok(
  $$select * from public.list_course_assignment_grades(
    'test-course-a-test-course-a-local', 'staff-review-one', null, 10
  )$$,
  'PT404',
  'course_not_found',
  'staff review cannot cross an offering boundary'
);

select pg_temp.test_reset_authentication();
set role ainigma_maintenance;
select private.transition_course_membership(
  current_setting('ainigma_staff_test.course_id')::uuid,
  current_setting('ainigma_staff_test.instructor_profile_id')::uuid,
  'instructor',
  'revoked',
  current_setting('ainigma_staff_test.owner_profile_id')::uuid,
  'staff review authorization test revoke'
);
select pg_temp.test_authenticate_as(pg_temp.test_auth_user_id('instructor'));
select extensions.throws_ok(
  $$select * from public.list_course_assignment_grades(
    'test-course-a-test-course-a-local', 'staff-review-one', null, 10
  )$$,
  'PT404',
  'course_not_found',
  'revoked staff membership cannot continue reviewing grades'
);

select * from extensions.finish();
rollback;
