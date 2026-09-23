begin;
\ir fixtures/seed_identities.inc
\ir fixtures/reset_rate_window.inc

create extension if not exists pgtap with schema extensions;
grant usage on schema extensions to ainigma_function_owner, ainigma_maintenance, ainigma_publisher;
grant ainigma_maintenance to postgres;

select extensions.no_plan();

select extensions.ok(
  has_function_privilege(
    'authenticated',
    'public.review_assignment_submission(text, uuid, boolean, integer, integer, text, text)',
    'EXECUTE'
  )
    and has_function_privilege(
      'authenticated',
      'public.get_my_assignment_submission(uuid)',
      'EXECUTE'
    )
    and has_function_privilege(
      'authenticated',
      'public.get_course_assignment_submission(text, uuid)',
      'EXECUTE'
    ),
  'authenticated callers receive the scoped manual-review RPC surface'
);
select extensions.ok(
  not has_function_privilege(
    'anon',
    'public.review_assignment_submission(text, uuid, boolean, integer, integer, text, text)',
    'EXECUTE'
  )
    and not has_function_privilege(
      'service_role',
      'public.review_assignment_submission(text, uuid, boolean, integer, integer, text, text)',
      'EXECUTE'
    )
    and not has_table_privilege('authenticated', 'private.assignment_submission_answers', 'SELECT')
    and not has_table_privilege('authenticated', 'private.assignment_grading_events', 'INSERT'),
  'manual review remains behind authenticated RPCs and private tables'
);

select extensions.ok(
  private.valid_assignment_subpart_contract(
    'learner_answer', 10, null, null, 4096, 'manual'
  ),
  'manual learner answers need only a byte limit'
);
select extensions.ok(
  not private.valid_assignment_subpart_contract(
    'shared_answer', 0, null, null, 4096, 'manual'
  )
    and not private.valid_assignment_subpart_contract(
      'learner_answer', 10, 'trim-v1', 'shared', 4096, 'manual'
    ),
  'manual grading rejects shared answers and verifier contracts'
);

select set_config(
  'ainigma_manual_review.vault_secret_id',
  vault.create_secret(
    'manual-review-test-pepper',
    'ainigma-manual-review-test',
    'temporary test secret',
    null
  )::text,
  true
);
set local role ainigma_maintenance;
select set_config(
  'ainigma_manual_review.pepper_key_id',
  private.register_assignment_verifier_pepper(
    current_setting('ainigma_manual_review.vault_secret_id')::uuid
  )::text,
  true
);
select pg_temp.test_reset_authentication();

set local role ainigma_publisher;
select extensions.is(
  private.publish_assignment_release(
    'test-course-a-test-course-a-local',
    pg_temp.test_course_release_id('test-course-a-local'),
    jsonb_build_array(
      jsonb_build_object(
        'assignment_key', 'manual-review-task',
        'assignment_version', '1.0.0',
        'backend', 'static',
        'points', jsonb_build_object('numerator', 10, 'denominator', 1),
        'group_key', 'manual-review-week',
        'submission_deadline', '2099-01-01T00:00:00Z',
        'subparts', jsonb_build_array(jsonb_build_object(
          'subpart_key', 'response',
          'subpart_type', 'learner_answer',
          'weight', 1,
          'is_required', true,
          'grading_mode', 'manual',
          'max_answer_bytes', 4096
        ))
      ),
      jsonb_build_object(
        'assignment_key', 'automatic-review-task',
        'assignment_version', '1.0.0',
        'backend', 'static',
        'points', jsonb_build_object('numerator', 5, 'denominator', 1),
        'group_key', 'manual-review-week',
        'submission_deadline', '2099-01-01T00:00:00Z',
        'subparts', jsonb_build_array(jsonb_build_object(
          'subpart_key', 'answer',
          'subpart_type', 'learner_answer',
          'weight', 1,
          'is_required', true,
          'normalizer', 'trim-v1',
          'verifier_kind', 'shared',
          'max_answer_bytes', 128,
          'shared_answer', 'automatic-answer',
          'pepper_id', current_setting('ainigma_manual_review.pepper_key_id')
        ))
      )
    ),
    pg_temp.test_course_release_id('test-course-a-local')
  ),
  2,
  'one publication transaction accepts manual and automatic assignments'
);
select pg_temp.test_reset_authentication();

select set_config(
  'ainigma_manual_review.manual_assignment_id',
  (
    select assignment.id::text
    from private.assignments as assignment
    where assignment.assignment_key = 'manual-review-task'
  ),
  true
);
select set_config(
  'ainigma_manual_review.automatic_assignment_id',
  (
    select assignment.id::text
    from private.assignments as assignment
    where assignment.assignment_key = 'automatic-review-task'
  ),
  true
);
select set_config(
  'ainigma_manual_review.course_id',
  (
    select course.id::text
    from public.courses as course
    where course.offering_key = 'test-course-a-local'
  ),
  true
);
select set_config(
  'ainigma_manual_review.owner_profile_id',
  (
    select link.profile_id::text
    from private.auth_user_links as link
    where link.auth_user_id = pg_temp.test_auth_user_id('owner')
  ),
  true
);
select set_config(
  'ainigma_manual_review.instructor_profile_id',
  (
    select link.profile_id::text
    from private.auth_user_links as link
    where link.auth_user_id = pg_temp.test_auth_user_id('instructor')
  ),
  true
);
select extensions.is(
  (
    select count(*)::integer
    from private.assignment_verifiers as verifier
    join private.assignment_version_subparts as subpart on subpart.id = verifier.subpart_id
    where subpart.grading_mode = 'manual'
  ),
  0,
  'manual assignments do not create verifier material'
);

select pg_temp.test_authenticate_as(pg_temp.test_auth_user_id('memberCourseA'));
select public.request_assignment_generation(
  current_setting('ainigma_manual_review.manual_assignment_id')::uuid,
  '1.0.0',
  'manual-generation-one'
);
select public.request_assignment_generation(
  current_setting('ainigma_manual_review.automatic_assignment_id')::uuid,
  '1.0.0',
  'automatic-generation-one'
);
select set_config(
  'ainigma_manual_review.manual_submission_id',
  (
    select submission_id::text
    from public.submit_assignment_answer(
      current_setting('ainigma_manual_review.manual_assignment_id')::uuid,
      'A learner-written explanation.',
      'manual-submission-one',
      'response'
    )
  ),
  true
);
select extensions.is(
  (
    select verdict
    from public.list_my_assignment_submissions(
      'test-course-a-test-course-a-local', 'manual-review-task', null, null, 10
    )
  ),
  'submitted_for_review',
  'manual answers are queued for review instead of auto-graded'
);
select extensions.is(
  (
    select count(*)::integer
    from public.get_my_assignment_progress('test-course-a-test-course-a-local', 'manual-review-task')
    where completed
  ),
  0,
  'an unreviewed manual answer does not complete progress'
);
select extensions.is(
  (
    select submitted_answer
    from public.get_my_assignment_submission(
      current_setting('ainigma_manual_review.manual_submission_id')::uuid
    )
  ),
  'A learner-written explanation.',
  'a learner can read their own retained answer'
);
select extensions.throws_ok(
  format(
    'select * from public.review_assignment_submission(%L, %L::uuid, true, 7, 1, %L, %L)',
    'test-course-a-test-course-a-local',
    current_setting('ainigma_manual_review.manual_submission_id'),
    'self review is forbidden',
    'learner-review-attempt'
  ),
  'PT404',
  'course_not_found',
  'learners cannot review their own offering submissions'
);
select pg_temp.test_reset_authentication();

select pg_temp.test_authenticate_as(pg_temp.test_auth_user_id('instructor'));
select extensions.is(
  (
    select submitted_answer
    from public.get_course_assignment_submission(
      'test-course-a-test-course-a-local',
      current_setting('ainigma_manual_review.manual_submission_id')::uuid
    )
  ),
  'A learner-written explanation.',
  'an instructor can read a retained answer in their own offering'
);
select extensions.throws_ok(
  format(
    'select * from public.get_course_assignment_submission(%L, %L::uuid)',
    'test-course-b-local',
    current_setting('ainigma_manual_review.manual_submission_id')
  ),
  'PT404',
  'course_not_found',
  'an instructor cannot read answers through another offering'
);
select extensions.throws_ok(
  format(
    'select * from public.review_assignment_submission(%L, %L::uuid, true, 11, 1, null, %L)',
    'test-course-a-test-course-a-local',
    current_setting('ainigma_manual_review.manual_submission_id'),
    'manual-review-too-many-points'
  ),
  'PT400',
  'assignment_review_points_exceed_maximum',
  'manual points cannot exceed the current subpart maximum'
);
select set_config(
  'ainigma_manual_review.instructor_event_id',
  (
    select grading_event_id::text
    from public.review_assignment_submission(
      'test-course-a-test-course-a-local',
      current_setting('ainigma_manual_review.manual_submission_id')::uuid,
      true,
      7,
      1,
      'Good reasoning; clarify the final step.',
      'manual-review-instructor-one'
    )
  ),
  true
);
select extensions.is(
  (
    select earned_points_numerator || '/' || earned_points_denominator
    from public.list_course_assignment_grades(
      'test-course-a-test-course-a-local', 'manual-review-task', null, 10
    )
  ),
  '7/1',
  'the instructor review becomes the current score projection'
);
select extensions.is(
  (
    select grading_event_id::text
    from public.review_assignment_submission(
      'test-course-a-test-course-a-local',
      current_setting('ainigma_manual_review.manual_submission_id')::uuid,
      true,
      7,
      1,
      'Good reasoning; clarify the final step.',
      'manual-review-instructor-one'
    )
  ),
  current_setting('ainigma_manual_review.instructor_event_id'),
  'an exact review retry returns the original event'
);
select extensions.throws_ok(
  format(
    'select * from public.review_assignment_submission(%L, %L::uuid, true, 8, 1, %L, %L)',
    'test-course-a-test-course-a-local',
    current_setting('ainigma_manual_review.manual_submission_id'),
    'changed retry',
    'manual-review-instructor-one'
  ),
  'PT409',
  'assignment_review_idempotency_conflict',
  'a changed review retry is rejected'
);
select pg_temp.test_reset_authentication();

select pg_temp.test_authenticate_as(pg_temp.test_auth_user_id('owner'));
select extensions.is(
  (
    select points_awarded_numerator || '/' || points_awarded_denominator
    from public.review_assignment_submission(
      'test-course-a-test-course-a-local',
      current_setting('ainigma_manual_review.manual_submission_id')::uuid,
      true,
      9,
      1,
      'Owner override.',
      'manual-review-owner-one'
    )
  ),
  '9/1',
  'the owner can append a later score override'
);
select pg_temp.test_reset_authentication();

select pg_temp.test_authenticate_as(pg_temp.test_auth_user_id('memberCourseA'));
select extensions.is(
  (
    select current_points_awarded_numerator || '/' || current_points_awarded_denominator
    from public.get_my_assignment_submission(
      current_setting('ainigma_manual_review.manual_submission_id')::uuid
    )
  ),
  '9/1',
  'the learner sees the latest current manual score'
);
select extensions.is(
  (
    select review_feedback
    from public.get_my_assignment_submission(
      current_setting('ainigma_manual_review.manual_submission_id')::uuid
    )
  ),
  'Owner override.',
  'the learner sees feedback from the latest review of that submission'
);
select set_config(
  'ainigma_manual_review.automatic_submission_id',
  (
    select submission_id::text
    from public.submit_assignment_answer(
      current_setting('ainigma_manual_review.automatic_assignment_id')::uuid,
      ' automatic-answer ',
      'automatic-submission-one',
      'answer'
    )
  ),
  true
);
select extensions.is(
  (
    select earned_points_numerator || '/' || earned_points_denominator
    from public.get_my_assignment_progress(
      'test-course-a-test-course-a-local', 'automatic-review-task'
    )
  ),
  '5/1',
  'automatic grading initially awards the published points'
);
select pg_temp.test_reset_authentication();

select pg_temp.test_authenticate_as(pg_temp.test_auth_user_id('instructor'));
select extensions.is(
  (
    select points_awarded_numerator || '/' || points_awarded_denominator || ':'
      || credit_numerator || '/' || credit_denominator
    from public.review_assignment_submission(
      'test-course-a-test-course-a-local',
      current_setting('ainigma_manual_review.automatic_submission_id')::uuid,
      true,
      10,
      3,
      'Partial credit override.',
      'automatic-review-two-thirds'
    )
  ),
  '10/3:2/3',
  'staff can override an automatically graded answer with exact fractional credit'
);
select pg_temp.test_reset_authentication();

select pg_temp.test_authenticate_as(pg_temp.test_auth_user_id('memberCourseA'));
select extensions.is(
  (
    select earned_points_numerator || '/' || earned_points_denominator
    from public.get_my_assignment_progress(
      'test-course-a-test-course-a-local', 'automatic-review-task'
    )
  ),
  '10/3',
  'learner progress uses manual partial credit after an automatic override'
);
select set_config(
  'ainigma_manual_review.automatic_retry_submission_id',
  (
    select submission_id::text
    from public.submit_assignment_answer(
      current_setting('ainigma_manual_review.automatic_assignment_id')::uuid,
      'automatic-answer',
      'automatic-submission-two',
      'answer'
    )
  ),
  true
);
select extensions.is(
  (
    select automatic_points_awarded_numerator || '/' || automatic_points_awarded_denominator
    from public.list_my_assignment_submissions(
      'test-course-a-test-course-a-local', 'automatic-review-task', null, null, 10
    )
    where submission_id = current_setting(
      'ainigma_manual_review.automatic_retry_submission_id'
    )::uuid
  ),
  '0/1',
  'a later automatic retry records its verdict without replacing staff points'
);
select extensions.is(
  (
    select earned_points_numerator || '/' || earned_points_denominator
    from public.get_my_assignment_progress(
      'test-course-a-test-course-a-local', 'automatic-review-task'
    )
  ),
  '10/3',
  'the staff override remains authoritative after an automatic retry'
);
select pg_temp.test_reset_authentication();

select pg_temp.test_authenticate_as(pg_temp.test_auth_user_id('instructor'));
select extensions.throws_ok(
  format(
    'select * from public.review_assignment_submission(%L, %L::uuid, false, 1, 1, null, %L)',
    'test-course-a-test-course-a-local',
    current_setting('ainigma_manual_review.automatic_retry_submission_id'),
    'automatic-review-invalid-incomplete'
  ),
  'PT400',
  'invalid_assignment_review_points',
  'an incomplete review must award zero points'
);
select public.review_assignment_submission(
  'test-course-a-test-course-a-local',
  current_setting('ainigma_manual_review.automatic_retry_submission_id')::uuid,
  false,
  0,
  1,
  'Please revise and resubmit.',
  'automatic-review-incomplete'
);
select pg_temp.test_reset_authentication();
select extensions.is(
  (
    select count(*)::integer
    from private.assignment_subpart_progress
    where assignment_id = current_setting(
      'ainigma_manual_review.automatic_assignment_id'
    )::uuid
  ),
  0,
  'an incomplete staff override removes the automatic completion projection'
);
select extensions.ok(
  (
    select generation_locked_at is null
    from private.assignment_learner_states
    where assignment_id = current_setting(
      'ainigma_manual_review.automatic_assignment_id'
    )::uuid
      and profile_id = (
        select profile_id from private.auth_user_links
        where auth_user_id = pg_temp.test_auth_user_id('memberCourseA')
      )
  ),
  'an incomplete review unlocks generation for revision'
);
-- A second learner supplies an unreviewed manual answer for retention and
-- archived-offering checks without disturbing the first learner's review trail.
select pg_temp.test_authenticate_as(pg_temp.test_auth_user_id('multiCourseLearner'));
select public.request_assignment_generation(
  current_setting('ainigma_manual_review.manual_assignment_id')::uuid,
  '1.0.0',
  'manual-generation-two'
);
select set_config(
  'ainigma_manual_review.unreviewed_submission_id',
  (
    select submission_id::text
    from public.submit_assignment_answer(
      current_setting('ainigma_manual_review.manual_assignment_id')::uuid,
      'This answer still needs a human review.',
      'manual-submission-two',
      'response'
    )
  ),
  true
);
select pg_temp.test_reset_authentication();

alter table private.assignment_submissions disable trigger assignment_submissions_reject_mutation;
update private.assignment_submissions
set answer_retention_until = '2000-01-01T00:00:00Z'
where submission_id in (
  current_setting('ainigma_manual_review.manual_submission_id')::uuid,
  current_setting('ainigma_manual_review.unreviewed_submission_id')::uuid
);
alter table private.assignment_submissions enable trigger assignment_submissions_reject_mutation;

set local role ainigma_maintenance;
select extensions.is(
  private.purge_assignment_submission_answers(100),
  0,
  'retention preserves unreviewed manual work and recently reviewed answers'
);
select pg_temp.test_reset_authentication();
select extensions.is(
  (
    select count(*)::integer
    from private.assignment_submission_answers
    where submission_id in (
      current_setting('ainigma_manual_review.manual_submission_id')::uuid,
      current_setting('ainigma_manual_review.unreviewed_submission_id')::uuid
    )
  ),
  2,
  'both protected manual answer payloads remain available'
);
select extensions.throws_ok(
  format(
    'update private.assignment_grading_events set feedback = %L where grading_event_id = %s',
    'rewritten feedback',
    current_setting('ainigma_manual_review.instructor_event_id')
  ),
  '55000',
  'private.assignment_grading_events is append-only',
  'review evidence is append-only'
);

update public.courses
set status = 'archived'
where offering_key = 'test-course-a-local';

select pg_temp.test_authenticate_as(pg_temp.test_auth_user_id('instructor'));
select extensions.throws_ok(
  format(
    'select * from public.review_assignment_submission(%L, %L::uuid, true, 6, 1, null, %L)',
    'test-course-a-test-course-a-local',
    current_setting('ainigma_manual_review.unreviewed_submission_id'),
    'archived-review-attempt'
  ),
  'PT409',
  'course_archived_read_only',
  'archived offerings reject new grading changes'
);
select extensions.is(
  (
    select grading_event_id::text
    from public.review_assignment_submission(
      'test-course-a-test-course-a-local',
      current_setting('ainigma_manual_review.manual_submission_id')::uuid,
      true,
      7,
      1,
      'Good reasoning; clarify the final step.',
      'manual-review-instructor-one'
    )
  ),
  current_setting('ainigma_manual_review.instructor_event_id'),
  'an exact pre-archive review retry remains idempotent'
);
select extensions.is(
  (
    select submitted_answer
    from public.get_course_assignment_submission(
      'test-course-a-test-course-a-local',
      current_setting('ainigma_manual_review.unreviewed_submission_id')::uuid
    )
  ),
  'This answer still needs a human review.',
  'archived offerings remain readable to their active staff'
);
select pg_temp.test_reset_authentication();

set local role ainigma_maintenance;
select private.transition_course_membership(
  current_setting('ainigma_manual_review.course_id')::uuid,
  current_setting('ainigma_manual_review.instructor_profile_id')::uuid,
  'instructor',
  'revoked',
  current_setting('ainigma_manual_review.owner_profile_id')::uuid,
  'manual review authorization regression'
);
select pg_temp.test_reset_authentication();

select pg_temp.test_authenticate_as(pg_temp.test_auth_user_id('instructor'));
select extensions.throws_ok(
  format(
    'select * from public.get_course_assignment_submission(%L, %L::uuid)',
    'test-course-a-local',
    current_setting('ainigma_manual_review.manual_submission_id')
  ),
  'PT404',
  'course_not_found',
  'revoked instructors immediately lose review and answer access'
);
select * from extensions.finish();
rollback;
