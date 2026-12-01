begin;
\ir fixtures/toolkit.sql

select extensions.no_plan();

select extensions.ok(
  private.valid_assignment_subpart_contract(
    'generated_answer', 10, null, null, 4096, 'manual'
  ),
  'manual participant answers need only a byte limit');
select extensions.ok(
  not private.valid_assignment_subpart_contract(
    'shared_answer', 0, null, null, 4096, 'manual'
  )
    and not private.valid_assignment_subpart_contract(
      'generated_answer', 10, 'trim-v1', 'shared', 4096, 'manual'
    ),
  'manual scoring rejects shared answers and verifier contracts');

select t.remember('vault_secret_id',
  vault.create_secret(
    'manual-review-test-pepper',
    'ainigma-manual-review-test',
    'temporary test secret',
    null
  )::text);
select t.remember('pepper_key_id',
  t.value('ainigma_maintenance', $$select private.register_assignment_verifier_pepper(t.id('vault_secret_id'))::text$$));
select t.is('ainigma_publisher',
  $$select private.publish_assignment_release(
    t.offering('a'),
    t.release_id('a'),
    jsonb_build_array(
      jsonb_build_object(
        'assignment_key', 'manual-review-task',
        'assignment_version', '1.0.0',
        'backend', 'static',
        'points', jsonb_build_object('numerator', 10, 'denominator', 1),
        'group_key', 'manual-review-week',
        'submission_deadline', '2099-01-01T00:00:00Z',
        'subparts', jsonb_build_array(jsonb_build_object(
          'subpart_key', 'response', 'subpart_type', 'generated_answer', 'weight', 1, 'is_required',
          true, 'scoring_mode', 'manual', 'max_answer_bytes', 4096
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
          'subpart_key', 'answer', 'subpart_type', 'generated_answer', 'weight', 1, 'is_required',
          true, 'normalizer', 'trim-v1', 'verifier_kind', 'shared', 'max_answer_bytes', 128,
          'shared_answer', 'automatic-answer', 'pepper_id', t.ref('pepper_key_id')
        ))
      )
    ),
    t.release_id('a')
  )$$,
  2, 'one publication transaction accepts manual and automatic assignments');

select t.remember('manual_assignment_id', t.assignment_id('manual-review-task')::text);
select t.remember('automatic_assignment_id', t.assignment_id('automatic-review-task')::text);
select t.remember('offering_id', t.offering_id('a')::text);
select t.remember('owner_profile_id', t.profile('owner')::text);
select t.remember('instructor_profile_id', t.profile('instructor')::text);
select extensions.is(
  (
    select count(*)::integer
    from private.assignment_verifiers as verifier
    join private.assignment_version_subparts as subpart on subpart.id = verifier.subpart_id
    where subpart.scoring_mode = 'manual'
  ),
  0, 'manual assignments do not create verifier material');
select t.act('memberCourseA',
  $$select public.request_assignment_generation(
    t.id('manual_assignment_id'), '1.0.0', 'manual-generation-one'
  )$$);
select t.act('memberCourseA',
  $$select public.request_assignment_generation(
    t.id('automatic_assignment_id'), '1.0.0', 'automatic-generation-one'
  )$$);
select t.remember('manual_submission_id',
  t.value('memberCourseA', $$select submission_id::text
  from public.submit_assignment_answer(
    t.id('manual_assignment_id'), 'A participant-written explanation.', 'manual-submission-one',
    'response'
  )$$));
select t.is('memberCourseA',
  $$select verdict
  from public.list_my_assignment_submissions(t.offering('a'), 'manual-review-task', null, null, 10)$$,
  'submitted_for_review', 'manual answers are queued for review instead of auto-graded');
select t.is('memberCourseA',
  $$select count(*)::integer
  from public.get_my_assignment_progress(t.offering('a'), 'manual-review-task')
  where completed$$,
  0, 'an unreviewed manual answer does not complete progress');
select t.is('memberCourseA',
  $$select submitted_answer
  from public.get_my_assignment_submission(t.id('manual_submission_id'))$$,
  'A participant-written explanation.', 'a participant can read their own retained answer');
select t.denied('memberCourseA',
  format(
    'select * from public.review_assignment_submission(%L, %L::uuid, true, 7, 1, %L, %L)',
    t.offering('a'),
    t.ref('manual_submission_id'),
    'self review is forbidden',
    'participant-review-attempt'
  ),
  'PT404', 'offering_not_found', 'participants cannot review their own offering submissions');
select t.is('instructor',
  $$select submitted_answer
  from public.get_offering_assignment_submission(t.offering('a'), t.id('manual_submission_id'))$$,
  'A participant-written explanation.', 'an instructor can read a retained answer in their own offering');
select t.denied('instructor',
  format(
    'select * from public.get_offering_assignment_submission(%L, %L::uuid)',
    (t.offering_row('b')).offering_key,
    t.ref('manual_submission_id')
  ),
  'PT404', 'offering_not_found', 'an instructor cannot read answers through another offering');
select t.denied('instructor',
  format(
    'select * from public.review_assignment_submission(%L, %L::uuid, true, 11, 1, null, %L)',
    t.offering('a'),
    t.ref('manual_submission_id'),
    'manual-review-too-many-points'
  ),
  'PT400', 'assignment_review_points_exceed_maximum',
  'manual points cannot exceed the current subpart maximum');
select t.remember('instructor_event_id',
  t.value('instructor', $$select score_event_id::text
  from public.review_assignment_submission(
    t.offering('a'), t.id('manual_submission_id'), true, 7, 1,
    'Good reasoning; clarify the final step.', 'manual-review-instructor-one'
  )$$));
select t.is('instructor',
  $$select earned_points_numerator || '/' || earned_points_denominator
  from public.list_offering_assignment_scores(t.offering('a'), 'manual-review-task', null, 10)$$,
  '7/1', 'the instructor review becomes the current score projection');
select t.is('instructor',
  $$select score_event_id::text
  from public.review_assignment_submission(
    t.offering('a'), t.id('manual_submission_id'), true, 7, 1,
    'Good reasoning; clarify the final step.', 'manual-review-instructor-one'
  )$$,
  t.ref('instructor_event_id'), 'an exact review retry returns the original event');
select t.denied('instructor',
  format(
    'select * from public.review_assignment_submission(%L, %L::uuid, true, 8, 1, %L, %L)',
    t.offering('a'),
    t.ref('manual_submission_id'),
    'changed retry',
    'manual-review-instructor-one'
  ),
  'PT409', 'assignment_review_idempotency_conflict', 'a changed review retry is rejected');
select t.is('owner',
  $$select points_awarded_numerator || '/' || points_awarded_denominator
  from public.review_assignment_submission(
    t.offering('a'), t.id('manual_submission_id'), true, 9, 1, 'Owner override.',
    'manual-review-owner-one'
  )$$,
  '9/1', 'the owner can append a later score override');
select t.returns('memberCourseA',
  $$select current_points_awarded_numerator || '/' || current_points_awarded_denominator as value_1,
    review_feedback
  from public.get_my_assignment_submission(t.id('manual_submission_id'))$$,
  jsonb_build_object('value_1', '9/1', 'review_feedback', 'Owner override.'),
  'the participant sees the latest current manual score; the participant sees feedback from the latest review of that submission');
select t.remember('automatic_submission_id',
  t.value('memberCourseA', $$select submission_id::text
  from public.submit_assignment_answer(
    t.id('automatic_assignment_id'), ' automatic-answer ', 'automatic-submission-one', 'answer'
  )$$));
select t.is('memberCourseA',
  $$select earned_points_numerator || '/' || earned_points_denominator
  from public.get_my_assignment_progress(t.offering('a'), 'automatic-review-task')$$,
  '5/1', 'automatic scoring initially awards the published points');
select t.is('instructor',
  $$select points_awarded_numerator || '/' || points_awarded_denominator || ':'
    || credit_numerator || '/' || credit_denominator
  from public.review_assignment_submission(
    t.offering('a'), t.id('automatic_submission_id'), true, 10, 3, 'Partial credit override.',
    'automatic-review-two-thirds'
  )$$,
  '10/3:2/3', 'staff can override an automatically graded answer with exact fractional credit');
select t.is('memberCourseA',
  $$select earned_points_numerator || '/' || earned_points_denominator
  from public.get_my_assignment_progress(t.offering('a'), 'automatic-review-task')$$,
  '10/3', 'participant progress uses manual partial credit after an automatic override');
select t.remember('automatic_retry_submission_id',
  t.value('memberCourseA', $$select submission_id::text
  from public.submit_assignment_answer(
    t.id('automatic_assignment_id'), 'automatic-answer', 'automatic-submission-two', 'answer'
  )$$));
select t.is('memberCourseA',
  $$select automatic_points_awarded_numerator || '/' || automatic_points_awarded_denominator
  from public.list_my_assignment_submissions(
    t.offering('a'), 'automatic-review-task', null, null, 10
  )
  where submission_id = t.id('automatic_retry_submission_id')$$,
  '0/1', 'a later automatic retry records its verdict without replacing staff points');
select t.is('memberCourseA',
  $$select earned_points_numerator || '/' || earned_points_denominator
  from public.get_my_assignment_progress(t.offering('a'), 'automatic-review-task')$$,
  '10/3', 'the staff override remains authoritative after an automatic retry');
select t.denied('instructor',
  format(
    'select * from public.review_assignment_submission(%L, %L::uuid, false, 1, 1, null, %L)',
    t.offering('a'),
    t.ref('automatic_retry_submission_id'),
    'automatic-review-invalid-incomplete'
  ),
  'PT400', 'invalid_assignment_review_points', 'an incomplete review must award zero points');
select t.act('instructor',
  $$select public.review_assignment_submission(
    t.offering('a'), t.id('automatic_retry_submission_id'), false, 0, 1,
    'Please revise and resubmit.', 'automatic-review-incomplete'
  )$$);
select t.row_count('private.assignment_subpart_progress',
  jsonb_build_object('assignment_id', t.id('automatic_assignment_id')), 0,
  'an incomplete staff override removes the automatic completion projection');
select extensions.ok(
  (
    select generation_locked_at is null
    from private.assignment_participant_states
    where assignment_id = t.id('automatic_assignment_id')
      and profile_id = t.profile('memberCourseA')
  ),
  'an incomplete review unlocks generation for revision');
-- A second participant supplies an unreviewed manual answer for retention and
-- archived-offering checks without disturbing the first participant's review trail.

select t.act('multiCourseParticipant',
  $$select public.request_assignment_generation(
    t.id('manual_assignment_id'), '1.0.0', 'manual-generation-two'
  )$$);
select t.remember('unreviewed_submission_id',
  t.value('multiCourseParticipant', $$select submission_id::text
  from public.submit_assignment_answer(
    t.id('manual_assignment_id'), 'This answer still needs a human review.',
    'manual-submission-two', 'response'
  )$$));

alter table private.assignment_submissions disable trigger assignment_submissions_reject_mutation;
update private.assignment_submissions
set answer_retention_until = '2000-01-01T00:00:00Z'
where submission_id in (
  t.id('manual_submission_id'),
  t.id('unreviewed_submission_id')
);
alter table private.assignment_submissions enable trigger assignment_submissions_reject_mutation;
select t.is('ainigma_maintenance',
  $$select private.purge_assignment_submission_answers(100)$$, 0,
  'retention preserves unreviewed manual work and recently reviewed answers');
select extensions.is(
  (
    select count(*)::integer
    from private.assignment_submission_answers
    where submission_id in (
      t.id('manual_submission_id'),
      t.id('unreviewed_submission_id')
    )
  ),
  2, 'both protected manual answer payloads remain available');
select extensions.throws_ok(
  format(
    'update private.assignment_score_events set feedback = %L where score_event_id = %s',
    'rewritten feedback',
    t.ref('instructor_event_id')
  ),
  '55000', 'private.assignment_score_events is append-only', 'review evidence is append-only');

update public.offerings
set status = 'archived'
where offering_key = (t.offering_row('a')).offering_key;
select t.denied('instructor',
  format(
    'select * from public.review_assignment_submission(%L, %L::uuid, true, 6, 1, null, %L)',
    t.offering('a'),
    t.ref('unreviewed_submission_id'),
    'archived-review-attempt'
  ),
  'PT409', 'offering_archived_read_only', 'archived offerings reject new scoring changes');
select t.is('instructor',
  $$select score_event_id::text
  from public.review_assignment_submission(
    t.offering('a'), t.id('manual_submission_id'), true, 7, 1,
    'Good reasoning; clarify the final step.', 'manual-review-instructor-one'
  )$$,
  t.ref('instructor_event_id'), 'an exact pre-archive review retry remains idempotent');
select t.is('instructor',
  $$select submitted_answer
  from public.get_offering_assignment_submission(t.offering('a'), t.id('unreviewed_submission_id'))$$,
  'This answer still needs a human review.',
  'archived offerings remain readable to their active staff');
select t.act('ainigma_maintenance',
  $$select private.transition_offering_membership(
    t.id('offering_id'), t.id('instructor_profile_id'), 'instructor', 'revoked',
    t.id('owner_profile_id'), 'manual review authorization regression'
  )$$);
select t.denied('instructor',
  format(
    'select * from public.get_offering_assignment_submission(%L, %L::uuid)',
    (t.offering_row('a')).offering_key,
    t.ref('manual_submission_id')
  ),
  'PT404', 'offering_not_found', 'revoked instructors immediately lose review and answer access');
select * from extensions.finish();
rollback;