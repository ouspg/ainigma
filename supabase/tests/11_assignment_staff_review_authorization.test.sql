begin;
\ir fixtures/seed_identities.inc

create extension if not exists pgtap with schema extensions;
grant usage on schema extensions to ainigma_function_owner, ainigma_maintenance, ainigma_publisher;
grant ainigma_maintenance to postgres;

select extensions.plan(25);

select extensions.ok(
  has_function_privilege(
    'authenticated',
    'public.list_course_assignment_grades(text, text, bigint, integer)',
    'EXECUTE'
  )
    and has_function_privilege(
      'authenticated',
      'public.list_course_assignment_submissions(text, text, timestamptz, uuid, integer)',
      'EXECUTE'
    ),
  'authenticated callers receive the staff review RPC surface'
);
select extensions.ok(
  not has_function_privilege(
    'anon',
    'public.list_course_assignment_grades(text, text, bigint, integer)',
    'EXECUTE'
  )
    and not has_function_privilege(
      'service_role',
      'public.list_course_assignment_submissions(text, text, timestamptz, uuid, integer)',
      'EXECUTE'
    )
    and not has_function_privilege(
      'ainigma_artifact_builder',
      'public.list_course_assignment_grades(text, text, bigint, integer)',
      'EXECUTE'
    ),
  'anonymous, service, and capability roles cannot call staff review RPCs'
);
select extensions.ok(
  not has_table_privilege('authenticated', 'private.assignment_submissions', 'SELECT')
    and not has_table_privilege('authenticated', 'private.assignment_submission_answers', 'SELECT')
    and not has_table_privilege('authenticated', 'private.assignment_grading_events', 'SELECT'),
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
select set_config(
  'ainigma_staff_test.definition_id',
  private.register_assignment_definition('test-course-a', 'staff-review-one')::text,
  true
);
select set_config(
  'ainigma_staff_test.version_id',
  private.register_assignment_version(
    current_setting('ainigma_staff_test.definition_id')::uuid,
    '1.0.0',
    'static',
    5,
    1,
    '{}'::private.assignment_capability[],
    '{}'::jsonb,
    null
  )::text,
  true
);
select set_config(
  'ainigma_staff_test.subpart_id',
  private.register_assignment_version_subpart(
    current_setting('ainigma_staff_test.version_id')::uuid,
    'answer',
    'learner_answer',
    5,
    true,
    'trim-v1',
    'shared',
    128
  )::text,
  true
);
select set_config(
  'ainigma_staff_test.verifier_id',
  private.register_shared_assignment_verifier(
    current_setting('ainigma_staff_test.version_id')::uuid,
    'answer',
    'letmein',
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
    pg_temp.test_course_release_id('test-course-a-local'),
    jsonb_build_array(jsonb_build_object(
      'assignment_key', 'staff-review-one',
      'assignment_version', '1.0.0'
    ))
  ),
  1,
  'staff-review version is pinned into the course release'
);
select pg_temp.test_reset_authentication();
set local role ainigma_publisher;
select extensions.is(
  private.publish_course_offering_assignments(
    'test-course-a-test-course-a-local',
    jsonb_build_array(jsonb_build_object(
      'assignment_key', 'staff-review-one',
      'group_key', 'staff-review-week',
      'submission_deadline', '2099-01-01T00:00:00Z'
    ))
  ),
  1,
  'staff-review assignment is published into one offering'
);
select pg_temp.test_reset_authentication();

select set_config(
  'ainigma_staff_test.assignment_id',
  (
    select assignment.id::text
    from private.assignments as assignment
    where assignment.assignment_key = 'staff-review-one'
  ),
  true
);
select set_config(
  'ainigma_staff_test.course_id',
  (
    select course.id::text
    from public.courses as course
    where course.offering_key = 'test-course-a-local'
  ),
  true
);
select set_config(
  'ainigma_staff_test.learner_profile_id',
  (
    select link.profile_id::text
    from private.auth_user_links as link
    where link.auth_user_id = pg_temp.test_auth_user_id('memberCourseA')
  ),
  true
);
select set_config(
  'ainigma_staff_test.owner_profile_id',
  (
    select link.profile_id::text
    from private.auth_user_links as link
    where link.auth_user_id = pg_temp.test_auth_user_id('owner')
  ),
  true
);
select set_config(
  'ainigma_staff_test.instructor_profile_id',
  (
    select link.profile_id::text
    from private.auth_user_links as link
    where link.auth_user_id = pg_temp.test_auth_user_id('instructor')
  ),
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
