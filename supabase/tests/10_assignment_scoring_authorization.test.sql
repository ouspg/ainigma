begin;
\ir fixtures/toolkit.sql

select extensions.plan(41);

-- Scoring state is reachable only through the RPCs below. Table existence and
-- forced RLS are covered for every table by 21_database_security_invariants.
select t.readable_columns(
  'ainigma_function_owner', 'vault.decrypted_secrets', array['id', 'decrypted_secret'],
  'the function owner can read only the Vault columns needed for HMAC'
);
select t.schemas_used_only_by('{}', 'no browser or worker role can use the Vault schema', 'vault');
select t.executable_only_by(
  '{}', 'no browser or worker role can create Vault secrets',
  'vault.create_secret(text, text, text, uuid)'
);
select extensions.ok(
  pg_get_function_result(
    'public.submit_assignment_answer(uuid, text, text, text)'::regprocedure
  ) not ilike '%submitted_answer%'
    and pg_get_function_result(
      'public.submit_assignment_answer(uuid, text, text, text)'::regprocedure
    ) not ilike '%digest%'
    and not exists (
      select 1
      from information_schema.columns
      where table_schema = 'private'
        and table_name = 'assignment_score_events'
        and column_name in ('submitted_answer', 'normalized_answer', 'expected_answer', 'expected_digest')
    ),
  'submission output and scoring evidence do not expose answer or verifier material');

-- One published assignment with three answer subparts and a bookmark.
-- Publication itself is exercised by the catalog and publication suites.
select t.register_pepper();
select t.publish_assignment('scoring-one');

select t.returns('memberCourseA',
  $$select status from public.request_assignment_generation(
    t.assignment_id('scoring-one'), t.assignment_version('scoring-one'), 'scoring-generation-1'
  )$$,
  '{"status": "ready"}', 'a static scoring assignment has a ready current generation');

-- Keep one real rolling window for the wrong answer, three correct subparts,
-- and their retries. Correct submissions must remain auditable without
-- consuming or resetting the wrong-answer budget.
select t.denied('memberCourseA',
  $$select * from public.submit_assignment_answer(
    t.assignment_id('scoring-one'), 'answer-without-subpart', 'scoring-omitted-subpart'
  )$$,
  'PT400', 'answer_subpart_required',
  'multiple answer-bearing subparts require an explicit subpart key');
select t.returns('memberCourseA',
  $$select verdict, attempt_number,
    points_awarded_numerator || '/' || points_awarded_denominator as points
  from public.submit_assignment_answer(
    t.assignment_id('scoring-one'), 'wrong', 'scoring-wrong-1', 'required'
  )$$,
  '{"verdict": "incorrect", "attempt_number": 1, "points": "0/1"}',
  'a wrong shared answer is incorrect, awards no points and is attempt one');
select t.row_count('private.assignment_subpart_progress',
  jsonb_build_object('profile_id', t.profile('memberCourseA'), 'assignment_id', t.assignment_id('scoring-one'), 'subpart_key', 'required'),
  0, 'incorrect answers do not create completion progress');
select t.remember('wrong_submission',
  (
    select submission.submission_id::text
    from private.assignment_submissions as submission
    where submission.profile_id = t.profile('memberCourseA')
      and submission.assignment_id = t.assignment_id('scoring-one')
      and submission.subpart_key = 'required'
  ));
select t.returns('memberCourseA',
  $$select submission_id = t.id('wrong_submission') as original
  from public.submit_assignment_answer(
    t.assignment_id('scoring-one'), 'wrong', 'scoring-wrong-1', 'required'
  )$$,
  '{"original": true}', 'matching submission retries return the original submission');
select t.row_count('private.assignment_submissions',
  jsonb_build_object('profile_id', t.profile('memberCourseA'), 'assignment_id', t.assignment_id('scoring-one'), 'subpart_key', 'required'),
  1, 'an idempotent key and its retry create one durable submission');
select t.denied('memberCourseA',
  $$select * from public.submit_assignment_answer(
    t.assignment_id('scoring-one'), 'different-answer', 'scoring-wrong-1', 'required'
  )$$,
  'PT409', 'submission_idempotency_conflict',
  'reusing an idempotency key with another answer is rejected');

select t.returns('memberCourseA',
  $$select verdict, attempt_number,
    points_awarded_numerator || '/' || points_awarded_denominator as points
  from public.submit_assignment_answer(
    t.assignment_id('scoring-one'), '  letmein  ', 'scoring-correct-1', 'required'
  )$$,
  '{"verdict": "correct", "attempt_number": 2, "points": "5/1"}',
  'the trim normalizer verifies the shared answer, awarding its points as attempt two');
select t.remember('correct_submission',
  (
    select submission.submission_id::text
    from private.assignment_submissions as submission
    where submission.profile_id = t.profile('memberCourseA')
      and submission.assignment_id = t.assignment_id('scoring-one')
      and submission.verdict = 'correct'
  ));
select extensions.is(
  (
    select to_jsonb(answer) - 'submission_id'
    from (
      select submission_id, submitted_answer, normalized_answer
      from private.assignment_submission_answers
    ) as answer
    where answer.submission_id = t.id('correct_submission')
  ),
  '{"submitted_answer": "  letmein  ", "normalized_answer": "letmein"}',
  'raw and normalized answers are retained separately from scoring evidence');
select t.row_count('private.assignment_score_events',
  jsonb_build_object('profile_id', t.profile('memberCourseA'), 'assignment_id', t.assignment_id('scoring-one'), 'subpart_key', 'required', 'event_kind', 'solve'),
  1, 'a first correct answer creates one append-only solve event');
select extensions.is(
  (
    select credit_numerator::text || '/' || credit_denominator::text
    from private.assignment_subpart_progress as progress
    where progress.profile_id = t.profile('memberCourseA')
      and progress.assignment_id = t.assignment_id('scoring-one')
      and progress.subpart_key = 'required'
  ),
  '1/1', 'successful verification creates full-credit progress');

select t.returns('memberCourseA',
  $$select completed from public.set_my_assignment_bookmark(
    t.offering('a'), 'scoring-one', t.assignment_version('scoring-one'), 'bookmark', true
  )$$,
  '{"completed": true}', 'participants can explicitly complete a bookmark subpart');
select t.returns('memberCourseA',
  $$select completed, earned_points_numerator || '/' || earned_points_denominator as points
  from public.get_my_assignment_progress(t.offering('a'), 'scoring-one')
  where subpart_key = 'bookmark'$$,
  '{"completed": true, "points": "0/1"}',
  'assignment progress reports bookmark completion separately and without points');

select t.returns('memberCourseA',
  $$select verdict, points_awarded_numerator || '/' || points_awarded_denominator as points
  from public.submit_assignment_answer(
    t.assignment_id('scoring-one'), ' optional-answer ', 'scoring-optional-1', 'optional'
  )$$,
  '{"verdict": "correct", "points": "2/1"}',
  'optional answer subparts verify independently and award their points');
select t.returns('memberCourseA',
  $$select distinct required_subparts_completed
  from public.get_my_assignment_progress(t.offering('a'), 'scoring-one')$$,
  '{"required_subparts_completed": 1}',
  'optional completion does not count toward required progress');
select extensions.ok(
  not exists (
    select 1
    from private.assignment_participant_states as state
    where state.profile_id = t.profile('memberCourseA')
      and state.assignment_id = t.assignment_id('scoring-one')
      and state.generation_locked_at is not null
  ),
  'bookmark and optional completion do not lock generation');

select t.returns('memberCourseA',
  $$select verdict, points_awarded_numerator || '/' || points_awarded_denominator as points
  from public.submit_assignment_answer(
    t.assignment_id('scoring-one'), 'zero-answer', 'scoring-zero-1', 'zero'
  )$$,
  '{"verdict": "correct", "points": "0/1"}',
  'a correct zero-point shared answer verifies and awards zero points');
select t.row_count('private.assignment_score_events',
  jsonb_build_object('profile_id', t.profile('memberCourseA'), 'assignment_id', t.assignment_id('scoring-one'), 'subpart_key', 'zero', 'event_kind', 'solve'),
  1, 'correct zero-point answers still create durable solve evidence');
select extensions.ok(
  exists (
    select 1
    from private.assignment_subpart_progress as progress
    where progress.profile_id = t.profile('memberCourseA')
      and progress.assignment_id = t.assignment_id('scoring-one')
      and progress.subpart_key = 'zero'
      and progress.credit_numerator = 1
      and progress.credit_denominator = 1
  ),
  'zero-point verification creates a completed progress row');
select extensions.ok(
  exists (
    select 1
    from private.assignment_participant_states as state
    where state.profile_id = t.profile('memberCourseA')
      and state.assignment_id = t.assignment_id('scoring-one')
      and state.generation_locked_at is not null
  ),
  'all required answer subparts lock future generation replacement');
select t.denied('memberCourseA',
  $$select * from public.request_assignment_generation(
    t.assignment_id('scoring-one'), t.assignment_version('scoring-one'),
    'scoring-generation-after-lock'
  )$$,
  'PT409', 'assignment_generation_locked',
  'the generation RPC rejects a new request after required verification');

-- Totals repeat on every subpart row, so `distinct` also proves they agree.
select t.returns('memberCourseA',
  $$select distinct
    required_subparts_completed, required_subparts_total,
    earned_points_total_numerator || '/' || earned_points_total_denominator as earned,
    available_points_total_numerator || '/' || available_points_total_denominator as available,
    required_progress_percent, progress_status
  from public.get_my_assignment_progress(t.offering('a'), 'scoring-one')$$,
  '{"required_subparts_completed": 2, "required_subparts_total": 2, "earned": "7/1",
    "available": "7/1", "required_progress_percent": 100, "progress_status": "completed"}',
  'assignment progress derives its totals from verification rows and immutable subparts');
select t.returns('memberCourseA',
  $$select count(*) as subparts,
    max(completion_source) filter (where subpart_key = 'required') as required_source,
    max(earned_points_numerator || '/' || earned_points_denominator)
      filter (where subpart_key = 'optional') as optional_points
  from public.get_my_assignment_progress(t.offering('a'), 'scoring-one')$$,
  '{"subparts": 4, "required_source": "solve", "optional_points": "2/1"}',
  'assignment progress exposes each subpart once, with its evidence source and points');
select t.returns('memberCourseA',
  $$select
    earned_points_numerator || '/' || earned_points_denominator as earned,
    available_points_numerator || '/' || available_points_denominator as available,
    progress_percent, progress_status, locked_assignments
  from public.get_my_offering_progress(t.offering('a'))$$,
  '{"earned": "7/1", "available": "7/1", "progress_percent": 100,
    "progress_status": "completed", "locked_assignments": 1}',
  'offering progress derives its totals from assignment progress and the current release');

-- Reuse the scoring fixture above rather than building a second rate-limit
-- scenario. No sleeps or limiter resets are needed.
select extensions.is(
  (select cardinality(recent_requests) from private.assignment_request_limits
  where profile_id = t.profile('memberCourseA')
    and scope_key = 'submission:' || t.assignment_id('scoring-one')),
  1, 'three correct subparts and their retries leave only the wrong answer in the budget');
select t.returns('memberCourseA',
  $$select verdict from public.submit_assignment_answer(
    t.assignment_id('scoring-one'), repeat('x', 129), 'scoring-invalid-format', 'required'
  )$$,
  '{"verdict": "invalid_format"}', 'invalid-format submissions consume the remaining budget');
select t.denied('memberCourseA',
  $$select public.submit_assignment_answer(
    t.assignment_id('scoring-one'), 'letmein', 'scoring-correct-locked-out', 'required'
  )$$,
  'PT429', 'assignment_request_rate_limited',
  'a new correct answer is also blocked during lockout, preventing a guessing oracle');
select t.returns('memberCourseA',
  $$select submission_id = t.id('correct_submission') as original
  from public.submit_assignment_answer(
    t.assignment_id('scoring-one'), '  letmein  ', 'scoring-correct-1', 'required'
  )$$,
  '{"original": true}', 'a matching correct replay remains available during lockout');
select t.row_count('private.assignment_submissions',
  jsonb_build_object('profile_id', t.profile('memberCourseA'), 'assignment_id', t.assignment_id('scoring-one')),
  5, 'all five graded attempts persist without duplicates from retries or throttled requests');
select t.denied('multiCourseParticipant',
  $$select public.submit_assignment_answer(
    t.assignment_id('scoring-one'), '  letmein  ', 'scoring-correct-1', 'required'
  )$$,
  'PT409', 'assignment_generation_required',
  'another student in the same offering cannot use the original student generation or retry');

select extensions.throws_ok(
  $$update private.assignment_submissions
  set points_awarded_numerator = points_awarded_numerator + 1
  where submission_id = t.id('correct_submission')$$,
  '55000', null, 'submission verdicts are append-only');
select extensions.throws_ok(
  $$delete from private.assignment_score_events
  where profile_id = t.profile('memberCourseA')
    and assignment_id = t.assignment_id('scoring-one')$$,
  '55000', null, 'solve evidence is append-only');

-- Who can read their own progress here: the active participants of offering A.
-- Staff, every other persona, malformed requests and every non-browser role
-- are denied.
select t.only(
  $$select * from public.get_my_assignment_progress(t.offering('a'), 'scoring-one')$$,
  array['memberCourseA', 'multiCourseParticipant'],
  'only active participants of the offering can read assignment scoring progress');
select t.denied('memberCourseB',
  $$select * from public.get_my_assignment_progress(t.offering('a'), 'scoring-one')$$, 'PT404',
  'assignment_not_found', 'a participant in another offering cannot read assignment scoring progress');
select t.denied('memberCourseB',
  $$select * from public.submit_assignment_answer(
    t.assignment_id('scoring-one'), 'letmein', 'scoring-cross-offering', 'required'
  )$$,
  'PT404', 'assignment_not_found', 'a participant in another offering cannot submit to the assignment');

select t.act('ainigma_maintenance',
  $$select private.transition_offering_membership(
    t.offering_id('a'), t.profile('memberCourseA'), 'participant', 'revoked', t.profile('owner'),
    'scoring authorization test revoke'
  )$$);
select t.denied('memberCourseA',
  $$select * from public.get_my_offering_progress(t.offering('a'))$$, 'PT404', 'offering_not_found',
  'revoked participants cannot read offering progress');
select t.denied('memberCourseA',
  $$select * from public.submit_assignment_answer(
    t.assignment_id('scoring-one'), 'letmein', 'scoring-revoked-replay', 'required'
  )$$,
  'PT404', 'assignment_not_found', 'revoked participants cannot create or replay submissions');

select * from extensions.finish();
rollback;
