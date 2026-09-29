begin;
\ir fixtures/seed_identities.inc

create extension if not exists pgtap with schema extensions;
grant usage on schema extensions to ainigma_function_owner, ainigma_maintenance, ainigma_publisher;
grant ainigma_maintenance to postgres;

select extensions.plan(84);

select extensions.has_table(
  'private',
  'assignment_verifier_peppers',
  'verifier pepper references table exists'
);
select extensions.has_table(
  'private',
  'assignment_verifiers',
  'assignment verifier table exists'
);
select extensions.has_table(
  'private',
  'assignment_submissions',
  'assignment submissions table exists'
);
select extensions.has_table(
  'private',
  'assignment_submission_answers',
  'retained submission answers table exists'
);
select extensions.has_table(
  'private',
  'assignment_grading_events',
  'append-only grading events table exists'
);
select extensions.has_table(
  'private',
  'assignment_subpart_progress',
  'subpart progress projection table exists'
);

select extensions.ok(
  (select relrowsecurity from pg_class where oid = 'private.assignment_verifier_peppers'::regclass),
  'verifier pepper references have RLS enabled'
);
select extensions.ok(
  (select relforcerowsecurity from pg_class where oid = 'private.assignment_verifier_peppers'::regclass),
  'verifier pepper references force RLS'
);
select extensions.ok(
  (select relrowsecurity from pg_class where oid = 'private.assignment_verifiers'::regclass)
    and (select relforcerowsecurity from pg_class where oid = 'private.assignment_verifiers'::regclass),
  'assignment verifiers have forced RLS'
);
select extensions.ok(
  (select relrowsecurity from pg_class where oid = 'private.assignment_submissions'::regclass)
    and (select relforcerowsecurity from pg_class where oid = 'private.assignment_submissions'::regclass),
  'assignment submissions have forced RLS'
);
select extensions.ok(
  (select relrowsecurity from pg_class where oid = 'private.assignment_submission_answers'::regclass)
    and (select relforcerowsecurity from pg_class where oid = 'private.assignment_submission_answers'::regclass),
  'retained submission answers have forced RLS'
);
select extensions.ok(
  (select relrowsecurity from pg_class where oid = 'private.assignment_grading_events'::regclass)
    and (select relforcerowsecurity from pg_class where oid = 'private.assignment_grading_events'::regclass),
  'grading events have forced RLS'
);
select extensions.ok(
  (select relrowsecurity from pg_class where oid = 'private.assignment_subpart_progress'::regclass)
    and (select relforcerowsecurity from pg_class where oid = 'private.assignment_subpart_progress'::regclass),
  'subpart progress has forced RLS'
);

select extensions.ok(
  not has_table_privilege('authenticated', 'private.assignment_verifier_peppers', 'SELECT')
    and not has_table_privilege('authenticated', 'private.assignment_verifiers', 'SELECT')
    and not has_table_privilege('authenticated', 'private.assignment_submissions', 'SELECT')
    and not has_table_privilege('authenticated', 'private.assignment_submission_answers', 'SELECT')
    and not has_table_privilege('authenticated', 'private.assignment_grading_events', 'SELECT')
    and not has_table_privilege('authenticated', 'private.assignment_subpart_progress', 'SELECT'),
  'authenticated callers cannot read grading tables directly'
);
select extensions.ok(
  not has_table_privilege('service_role', 'private.assignment_verifier_peppers', 'SELECT')
    and not has_table_privilege('service_role', 'private.assignment_verifiers', 'SELECT')
    and not has_table_privilege('service_role', 'private.assignment_submissions', 'SELECT')
    and not has_table_privilege('service_role', 'private.assignment_submission_answers', 'SELECT')
    and not has_table_privilege('service_role', 'private.assignment_grading_events', 'SELECT')
    and not has_table_privilege('service_role', 'private.assignment_subpart_progress', 'SELECT'),
  'service role cannot read grading tables directly'
);
select extensions.ok(
  not has_table_privilege('ainigma_artifact_builder', 'private.assignment_verifiers', 'SELECT')
    and not has_table_privilege('ainigma_artifact_builder', 'private.assignment_submissions', 'INSERT')
    and not has_table_privilege('ainigma_instance_worker', 'private.assignment_verifiers', 'SELECT')
    and not has_table_privilege('ainigma_instance_worker', 'private.assignment_submission_answers', 'INSERT'),
  'artifact and instance capability roles cannot access grading tables directly'
);

select extensions.ok(
  has_function_privilege(
    'authenticated',
    'public.submit_assignment_answer(uuid, text, text, text)',
    'EXECUTE'
  ),
  'authenticated learners can submit through the grading RPC'
);
select extensions.ok(
  has_function_privilege(
    'authenticated',
    'public.get_my_assignment_progress(text, text)',
    'EXECUTE'
  )
    and has_function_privilege(
      'authenticated',
      'public.get_my_course_progress(text)',
      'EXECUTE'
    ),
  'authenticated learners can read progress through the public RPCs'
);
select extensions.ok(
  not has_function_privilege(
    'anon',
    'public.submit_assignment_answer(uuid, text, text, text)',
    'EXECUTE'
  )
    and not has_function_privilege(
      'service_role',
      'public.submit_assignment_answer(uuid, text, text, text)',
      'EXECUTE'
    )
    and not has_function_privilege(
      'ainigma_maintenance',
      'public.submit_assignment_answer(uuid, text, text, text)',
      'EXECUTE'
    )
    and not has_function_privilege(
      'ainigma_instance_worker',
      'public.submit_assignment_answer(uuid, text, text, text)',
      'EXECUTE'
    ),
  'only authenticated callers can execute the submission RPC'
);
select extensions.ok(
  has_function_privilege(
    'ainigma_maintenance',
    'private.register_assignment_verifier_pepper(uuid)',
    'EXECUTE'
  )
    and has_function_privilege(
      'ainigma_publisher',
      'private.register_shared_assignment_verifier(uuid, text, text, uuid)',
      'EXECUTE'
    ),
  'maintenance and publisher roles receive only their verifier registration APIs'
);
select extensions.ok(
  not has_function_privilege(
    'authenticated',
    'private.register_shared_assignment_verifier(uuid, text, text, uuid)',
    'EXECUTE'
  )
    and not has_function_privilege(
      'ainigma_artifact_builder',
      'private.register_shared_assignment_verifier(uuid, text, text, uuid)',
      'EXECUTE'
    )
    and not has_function_privilege(
      'ainigma_instance_worker',
      'private.register_assignment_verifier_pepper(uuid)',
      'EXECUTE'
    ),
  'learners and capability workers cannot register verifier material'
);
select extensions.ok(
  has_schema_privilege('ainigma_function_owner', 'vault', 'USAGE')
    and has_column_privilege(
      'ainigma_function_owner',
      'vault.decrypted_secrets',
      'id',
      'SELECT'
    )
    and has_column_privilege(
      'ainigma_function_owner',
      'vault.decrypted_secrets',
      'decrypted_secret',
      'SELECT'
    ),
  'the function owner can read only the Vault columns needed for HMAC'
);
select extensions.ok(
  not has_schema_privilege('authenticated', 'vault', 'USAGE')
    and not has_schema_privilege('ainigma_artifact_builder', 'vault', 'USAGE')
    and not has_schema_privilege('ainigma_instance_worker', 'vault', 'USAGE')
    and not has_function_privilege(
      'anon',
      'vault.create_secret(text, text, text, uuid)',
      'EXECUTE'
    )
    and not has_function_privilege(
      'authenticated',
      'vault.create_secret(text, text, text, uuid)',
      'EXECUTE'
    )
    and not has_function_privilege(
      'ainigma_instance_worker',
      'vault.create_secret(text, text, text, uuid)',
      'EXECUTE'
    ),
  'browser and worker roles cannot access Vault or create secrets'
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
        and table_name = 'assignment_grading_events'
        and column_name in ('submitted_answer', 'normalized_answer', 'expected_answer', 'expected_digest')
    ),
  'submission output and grading evidence do not expose answer or verifier material'
);

select set_config(
  'ainigma_grading_test.vault_secret_id',
  vault.create_secret(
    'grading-test-pepper',
    'ainigma-grading-test',
    'temporary test secret',
    null
  )::text,
  true
);
set local role ainigma_maintenance;
select set_config(
  'ainigma_grading_test.pepper_key_id',
  private.register_assignment_verifier_pepper(
    current_setting('ainigma_grading_test.vault_secret_id')::uuid
  )::text,
  true
);
select pg_temp.test_reset_authentication();

set local role ainigma_publisher;
select set_config(
  'ainigma_grading_test.definition_id',
  private.register_assignment_definition('test-course-a', 'grading-one')::text,
  true
);
select set_config(
  'ainigma_grading_test.version_id',
  private.register_assignment_version(
    current_setting('ainigma_grading_test.definition_id')::uuid,
    '1.0.0',
    'static',
    7,
    1,
    '{}'::private.assignment_capability[],
    '{}'::jsonb,
    null
  )::text,
  true
);
select set_config(
  'ainigma_grading_test.required_subpart_id',
  private.register_assignment_version_subpart(
    current_setting('ainigma_grading_test.version_id')::uuid,
    'required',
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
  'ainigma_grading_test.zero_subpart_id',
  private.register_assignment_version_subpart(
    current_setting('ainigma_grading_test.version_id')::uuid,
    'zero',
    'shared_answer',
    0,
    true,
    'exact-v1',
    'shared',
    128
  )::text,
  true
);
select set_config(
  'ainigma_grading_test.optional_subpart_id',
  private.register_assignment_version_subpart(
    current_setting('ainigma_grading_test.version_id')::uuid,
    'optional',
    'learner_answer',
    2,
    false,
    'trim-v1',
    'shared',
    128
  )::text,
  true
);
select set_config(
  'ainigma_grading_test.bookmark_subpart_id',
  private.register_assignment_version_subpart(
    current_setting('ainigma_grading_test.version_id')::uuid,
    'bookmark',
    'bookmark',
    0,
    false,
    null,
    null,
    null
  )::text,
  true
);
select extensions.ok(
  current_setting('ainigma_grading_test.definition_id') <> ''
    and current_setting('ainigma_grading_test.version_id') <> '',
  'publisher registration creates an immutable grading fixture'
);

select set_config(
  'ainigma_grading_test.required_verifier_id',
  private.register_shared_assignment_verifier(
    current_setting('ainigma_grading_test.version_id')::uuid,
    'required',
    'letmein',
    current_setting('ainigma_grading_test.pepper_key_id')::uuid
  )::text,
  true
);
select set_config(
  'ainigma_grading_test.zero_verifier_id',
  private.register_shared_assignment_verifier(
    current_setting('ainigma_grading_test.version_id')::uuid,
    'zero',
    'zero-answer',
    current_setting('ainigma_grading_test.pepper_key_id')::uuid
  )::text,
  true
);
select set_config(
  'ainigma_grading_test.optional_verifier_id',
  private.register_shared_assignment_verifier(
    current_setting('ainigma_grading_test.version_id')::uuid,
    'optional',
    'optional-answer',
    current_setting('ainigma_grading_test.pepper_key_id')::uuid
  )::text,
  true
);
select extensions.ok(
  current_setting('ainigma_grading_test.required_verifier_id') <> ''
    and current_setting('ainigma_grading_test.zero_verifier_id') <> ''
    and current_setting('ainigma_grading_test.optional_verifier_id') <> '',
  'publisher registration stores shared verifier identities'
);
select extensions.is(
  private.publish_course_release_assignments(
    pg_temp.test_course_release_id('test-course-a-local'),
    jsonb_build_array(jsonb_build_object(
      'assignment_key', 'grading-one',
      'assignment_version', '1.0.0'
    ))
  ),
  1,
  'publisher maps the grading version into the release'
);
select pg_temp.test_reset_authentication();
set local role ainigma_publisher;
select extensions.is(
  private.publish_course_offering_assignments(
    'test-course-a-test-course-a-local',
    jsonb_build_array(jsonb_build_object(
      'assignment_key', 'grading-one',
      'group_key', 'grading-week',
      'submission_deadline', '2099-01-01T00:00:00Z'
    ))
  ),
  1,
  'publisher creates the offering-specific grading assignment'
);
select pg_temp.test_reset_authentication();

select set_config(
  'ainigma_grading_test.assignment_id',
  (
    select assignment.id::text
    from private.assignments as assignment
    where assignment.assignment_key = 'grading-one'
  ),
  true
);
select set_config(
  'ainigma_grading_test.course_id',
  (
    select course.id::text
    from public.courses as course
    where course.offering_key = 'test-course-a-local'
  ),
  true
);
select set_config(
  'ainigma_grading_test.member_a_profile_id',
  (
    select link.profile_id::text
    from private.auth_user_links as link
    where link.auth_user_id = pg_temp.test_auth_user_id('memberCourseA')
  ),
  true
);
select set_config(
  'ainigma_grading_test.member_b_profile_id',
  (
    select link.profile_id::text
    from private.auth_user_links as link
    where link.auth_user_id = pg_temp.test_auth_user_id('memberCourseB')
  ),
  true
);
select set_config(
  'ainigma_grading_test.owner_profile_id',
  (
    select link.profile_id::text
    from private.auth_user_links as link
    where link.auth_user_id = pg_temp.test_auth_user_id('owner')
  ),
  true
);

select pg_temp.test_authenticate_as(pg_temp.test_auth_user_id('memberCourseA'));
select set_config(
  'ainigma_grading_test.generation_id',
  (
    select generation_id::text
    from public.request_assignment_generation(
      current_setting('ainigma_grading_test.assignment_id')::uuid,
      '1.0.0',
      'grading-generation-1'
    )
  ),
  true
);
select extensions.is(
  (
    select status
    from public.request_assignment_generation(
      current_setting('ainigma_grading_test.assignment_id')::uuid,
      '1.0.0',
      'grading-generation-1'
    )
  ),
  'ready',
  'a static grading assignment has a ready current generation'
);
-- Keep one real rolling window for the wrong answer, three correct subparts,
-- and their retries. Correct submissions must remain auditable without
-- consuming or resetting the wrong-answer budget.
select extensions.throws_ok(
  $$select * from public.submit_assignment_answer(
    current_setting('ainigma_grading_test.assignment_id')::uuid,
    'answer-without-subpart',
    'grading-omitted-subpart'
  )$$,
  'PT400',
  'answer_subpart_required',
  'multiple answer-bearing subparts require an explicit subpart key'
);
select set_config(
  'ainigma_grading_test.wrong_submission_id',
  (
    select submission_id::text
    from public.submit_assignment_answer(
      current_setting('ainigma_grading_test.assignment_id')::uuid,
      'wrong',
      'grading-wrong-1',
      'required'
    )
  ),
  true
);
select extensions.is(
  (
    select verdict
    from public.submit_assignment_answer(
      current_setting('ainigma_grading_test.assignment_id')::uuid,
      'wrong',
      'grading-wrong-1',
      'required'
    )
  ),
  'incorrect',
  'a wrong shared answer produces an incorrect verdict'
);
select extensions.is(
  (
    select points_awarded_numerator || '/' || points_awarded_denominator
    from public.submit_assignment_answer(
      current_setting('ainigma_grading_test.assignment_id')::uuid,
      'wrong',
      'grading-wrong-1',
      'required'
    )
  ),
  '0/1',
  'incorrect answers award no points'
);
select extensions.is(
  (
    select attempt_number
    from public.submit_assignment_answer(
      current_setting('ainigma_grading_test.assignment_id')::uuid,
      'wrong',
      'grading-wrong-1',
      'required'
    )
  ),
  1,
  'the first submission receives attempt one'
);
select pg_temp.test_reset_authentication();
select extensions.ok(
  not exists (
    select 1
    from private.assignment_subpart_progress as progress
    where progress.profile_id = current_setting('ainigma_grading_test.member_a_profile_id')::uuid
      and progress.assignment_id = current_setting('ainigma_grading_test.assignment_id')::uuid
      and progress.subpart_key = 'required'
  ),
  'incorrect answers do not create completion progress'
);
select extensions.is(
  (
    select count(*)::integer
    from private.assignment_submissions as submission
    where submission.profile_id = current_setting('ainigma_grading_test.member_a_profile_id')::uuid
      and submission.assignment_id = current_setting('ainigma_grading_test.assignment_id')::uuid
      and submission.subpart_key = 'required'
  ),
  1,
  'the first idempotent key creates one durable submission'
);
select pg_temp.test_authenticate_as(pg_temp.test_auth_user_id('memberCourseA'));
select extensions.is(
  (
    select submission_id::text
    from public.submit_assignment_answer(
      current_setting('ainigma_grading_test.assignment_id')::uuid,
      'wrong',
      'grading-wrong-1',
      'required'
    )
  ),
  current_setting('ainigma_grading_test.wrong_submission_id'),
  'matching submission retries return the original submission'
);
select extensions.throws_ok(
  $$select * from public.submit_assignment_answer(
    current_setting('ainigma_grading_test.assignment_id')::uuid,
    'different-answer',
    'grading-wrong-1',
    'required'
  )$$,
  'PT409',
  'submission_idempotency_conflict',
  'reusing an idempotency key with another answer is rejected'
);

select set_config(
  'ainigma_grading_test.correct_submission_id',
  (
    select submission_id::text
    from public.submit_assignment_answer(
      current_setting('ainigma_grading_test.assignment_id')::uuid,
      '  letmein  ',
      'grading-correct-1',
      'required'
    )
  ),
  true
);
select extensions.is(
  (
    select verdict
    from public.submit_assignment_answer(
      current_setting('ainigma_grading_test.assignment_id')::uuid,
      '  letmein  ',
      'grading-correct-1',
      'required'
    )
  ),
  'correct',
  'the trim normalizer verifies the expected shared answer'
);
select extensions.is(
  (
    select points_awarded_numerator || '/' || points_awarded_denominator
    from public.submit_assignment_answer(
      current_setting('ainigma_grading_test.assignment_id')::uuid,
      '  letmein  ',
      'grading-correct-1',
      'required'
    )
  ),
  '5/1',
  'a first correct learner answer awards its configured points'
);
select extensions.is(
  (
    select attempt_number
    from public.submit_assignment_answer(
      current_setting('ainigma_grading_test.assignment_id')::uuid,
      '  letmein  ',
      'grading-correct-1',
      'required'
    )
  ),
  2,
  'the correct retry after one wrong answer receives attempt two'
);
select pg_temp.test_reset_authentication();
select extensions.is(
  (
    select submitted_answer
    from private.assignment_submission_answers
    where submission_id = current_setting('ainigma_grading_test.correct_submission_id')::uuid
  ),
  '  letmein  ',
  'raw answers are retained separately from grading evidence'
);
select extensions.is(
  (
    select normalized_answer
    from private.assignment_submission_answers
    where submission_id = current_setting('ainigma_grading_test.correct_submission_id')::uuid
  ),
  'letmein',
  'normalized answers are stored separately for retention and audit'
);
select extensions.is(
  (
    select count(*)::integer
    from private.assignment_grading_events as event_row
    where event_row.profile_id = current_setting('ainigma_grading_test.member_a_profile_id')::uuid
      and event_row.assignment_id = current_setting('ainigma_grading_test.assignment_id')::uuid
      and event_row.subpart_key = 'required'
      and event_row.event_kind = 'award'
  ),
  1,
  'a first correct answer creates one append-only award event'
);
select extensions.is(
  (
    select credit_numerator::text || '/' || credit_denominator::text
    from private.assignment_subpart_progress as progress
    where progress.profile_id = current_setting('ainigma_grading_test.member_a_profile_id')::uuid
      and progress.assignment_id = current_setting('ainigma_grading_test.assignment_id')::uuid
      and progress.subpart_key = 'required'
  ),
  '1/1',
  'successful verification creates full-credit progress'
);
select pg_temp.test_authenticate_as(pg_temp.test_auth_user_id('memberCourseA'));

select extensions.is(
  (
    select completed
    from public.set_my_assignment_bookmark(
      'test-course-a-test-course-a-local',
      'grading-one',
      '1.0.0',
      'bookmark',
      true
    )
  ),
  true,
  'learners can explicitly complete a bookmark subpart'
);
select pg_temp.test_reset_authentication();
select extensions.ok(
  not exists (
    select 1
    from private.assignment_learner_states as state
    where state.profile_id = current_setting('ainigma_grading_test.member_a_profile_id')::uuid
      and state.assignment_id = current_setting('ainigma_grading_test.assignment_id')::uuid
      and state.generation_locked_at is not null
  ),
  'bookmark completion does not lock generation'
);
select pg_temp.test_authenticate_as(pg_temp.test_auth_user_id('memberCourseA'));
select extensions.is(
  (
    select completed
    from public.get_my_assignment_progress('test-course-a-test-course-a-local', 'grading-one')
    where subpart_key = 'bookmark'
  ),
  true,
  'assignment progress reports bookmark completion separately'
);
select extensions.is(
  (
    select earned_points_numerator || '/' || earned_points_denominator
    from public.get_my_assignment_progress('test-course-a-test-course-a-local', 'grading-one')
    where subpart_key = 'bookmark'
  ),
  '0/1',
  'bookmark completion never awards points'
);

select set_config(
  'ainigma_grading_test.optional_submission_id',
  (
    select submission_id::text
    from public.submit_assignment_answer(
      current_setting('ainigma_grading_test.assignment_id')::uuid,
      ' optional-answer ',
      'grading-optional-1',
      'optional'
    )
  ),
  true
);
select extensions.is(
  (
    select verdict
    from public.submit_assignment_answer(
      current_setting('ainigma_grading_test.assignment_id')::uuid,
      ' optional-answer ',
      'grading-optional-1',
      'optional'
    )
  ),
  'correct',
  'optional answer subparts can be verified independently'
);
select extensions.is(
  (
    select points_awarded_numerator || '/' || points_awarded_denominator
    from public.submit_assignment_answer(
      current_setting('ainigma_grading_test.assignment_id')::uuid,
      ' optional-answer ',
      'grading-optional-1',
      'optional'
    )
  ),
  '2/1',
  'optional correct answers receive their configured points'
);
select extensions.is(
  (
    select required_subparts_completed
    from public.get_my_assignment_progress('test-course-a-test-course-a-local', 'grading-one')
    limit 1
  ),
  1,
  'optional completion does not count toward required progress'
);
select pg_temp.test_reset_authentication();
select extensions.ok(
  not exists (
    select 1
    from private.assignment_learner_states as state
    where state.profile_id = current_setting('ainigma_grading_test.member_a_profile_id')::uuid
      and state.assignment_id = current_setting('ainigma_grading_test.assignment_id')::uuid
      and state.generation_locked_at is not null
  ),
  'optional completion does not lock generation'
);
select pg_temp.test_authenticate_as(pg_temp.test_auth_user_id('memberCourseA'));

select set_config(
  'ainigma_grading_test.zero_submission_id',
  (
    select submission_id::text
    from public.submit_assignment_answer(
      current_setting('ainigma_grading_test.assignment_id')::uuid,
      'zero-answer',
      'grading-zero-1',
      'zero'
    )
  ),
  true
);
select extensions.is(
  (
    select verdict
    from public.submit_assignment_answer(
      current_setting('ainigma_grading_test.assignment_id')::uuid,
      'zero-answer',
      'grading-zero-1',
      'zero'
    )
  ),
  'correct',
  'a correct zero-point shared answer still verifies successfully'
);
select extensions.is(
  (
    select points_awarded_numerator || '/' || points_awarded_denominator
    from public.submit_assignment_answer(
      current_setting('ainigma_grading_test.assignment_id')::uuid,
      'zero-answer',
      'grading-zero-1',
      'zero'
    )
  ),
  '0/1',
  'correct zero-point answers award zero points'
);
select pg_temp.test_reset_authentication();
select extensions.is(
  (
    select count(*)::integer
    from private.assignment_grading_events as event_row
    where event_row.profile_id = current_setting('ainigma_grading_test.member_a_profile_id')::uuid
      and event_row.assignment_id = current_setting('ainigma_grading_test.assignment_id')::uuid
      and event_row.subpart_key = 'zero'
      and event_row.event_kind = 'award'
  ),
  1,
  'correct zero-point answers still create durable award evidence'
);
select extensions.ok(
  exists (
    select 1
    from private.assignment_subpart_progress as progress
    where progress.profile_id = current_setting('ainigma_grading_test.member_a_profile_id')::uuid
      and progress.assignment_id = current_setting('ainigma_grading_test.assignment_id')::uuid
      and progress.subpart_key = 'zero'
      and progress.credit_numerator = 1
      and progress.credit_denominator = 1
  ),
  'zero-point verification creates a completed progress row'
);
select extensions.ok(
  exists (
    select 1
    from private.assignment_learner_states as state
    where state.profile_id = current_setting('ainigma_grading_test.member_a_profile_id')::uuid
      and state.assignment_id = current_setting('ainigma_grading_test.assignment_id')::uuid
      and state.generation_locked_at is not null
  ),
  'all required answer subparts lock future generation replacement'
);
select pg_temp.test_authenticate_as(pg_temp.test_auth_user_id('memberCourseA'));
select extensions.throws_ok(
  $$select * from public.request_assignment_generation(
    current_setting('ainigma_grading_test.assignment_id')::uuid,
    '1.0.0',
    'grading-generation-after-lock'
  )$$,
  'PT409',
  'assignment_generation_locked',
  'the generation RPC rejects a new request after required verification'
);
select extensions.is(
  (
    select required_subparts_completed
    from public.get_my_assignment_progress('test-course-a-test-course-a-local', 'grading-one')
    limit 1
  ),
  2,
  'assignment progress counts all required answer verifications'
);
select extensions.is(
  (
    select required_subparts_total
    from public.get_my_assignment_progress('test-course-a-test-course-a-local', 'grading-one')
    limit 1
  ),
  2,
  'bookmark and optional subparts do not inflate required totals'
);
select extensions.is(
  (
    select earned_points_total_numerator || '/' || earned_points_total_denominator
    from public.get_my_assignment_progress('test-course-a-test-course-a-local', 'grading-one')
    limit 1
  ),
  '7/1',
  'assignment progress derives earned totals from verification rows'
);
select extensions.is(
  (
    select available_points_total_numerator || '/' || available_points_total_denominator
    from public.get_my_assignment_progress('test-course-a-test-course-a-local', 'grading-one')
    limit 1
  ),
  '7/1',
  'assignment progress derives available totals from immutable subparts'
);
select extensions.is(
  (
    select required_progress_percent
    from public.get_my_assignment_progress('test-course-a-test-course-a-local', 'grading-one')
    limit 1
  ),
  100,
  'assignment progress returns an integer required completion percentage'
);
select extensions.is(
  (
    select progress_status
    from public.get_my_assignment_progress('test-course-a-test-course-a-local', 'grading-one')
    limit 1
  ),
  'completed',
  'assignment progress reports completed status'
);
select extensions.is(
  (
    select completion_source
    from public.get_my_assignment_progress('test-course-a-test-course-a-local', 'grading-one')
    where subpart_key = 'required'
  ),
  'verification',
  'answer completion is sourced from verification evidence'
);
select extensions.is(
  (
    select count(*)::integer
    from public.get_my_assignment_progress('test-course-a-test-course-a-local', 'grading-one')
  ),
  4,
  'assignment progress exposes each configured subpart once'
);
select extensions.is(
  (
    select earned_points_numerator || '/' || earned_points_denominator
    from public.get_my_assignment_progress('test-course-a-test-course-a-local', 'grading-one')
    where subpart_key = 'optional'
  ),
  '2/1',
  'assignment progress includes optional earned points in totals'
);
select extensions.is(
  (
    select earned_points_numerator || '/' || earned_points_denominator
    from public.get_my_course_progress('test-course-a-test-course-a-local')
  ),
  '7/1',
  'course progress derives earned totals from assignment progress'
);
select extensions.is(
  (
    select available_points_numerator || '/' || available_points_denominator
    from public.get_my_course_progress('test-course-a-test-course-a-local')
  ),
  '7/1',
  'course progress derives available totals from the current release'
);
select extensions.is(
  (
    select progress_percent
    from public.get_my_course_progress('test-course-a-test-course-a-local')
  ),
  100,
  'course progress returns an integer percentage'
);
select extensions.is(
  (
    select progress_status
    from public.get_my_course_progress('test-course-a-test-course-a-local')
  ),
  'completed',
  'course progress reports the completed status'
);
select extensions.is(
  (
    select locked_assignments
    from public.get_my_course_progress('test-course-a-test-course-a-local')
  ),
  1,
  'course progress counts the locked assignment once'
);

-- Reuse the grading fixture above rather than building a second rate-limit
-- scenario. No sleeps or limiter resets are needed.
select pg_temp.test_reset_authentication();
select extensions.is(
  (select cardinality(recent_requests) from private.assignment_request_limits
    where profile_id = current_setting('ainigma_grading_test.member_a_profile_id')::uuid
      and scope_key = 'submission:' || current_setting('ainigma_grading_test.assignment_id')),
  1, 'three correct subparts and their retries leave only the wrong answer in the budget'
);
select pg_temp.test_authenticate_as(pg_temp.test_auth_user_id('memberCourseA'));
select extensions.is(
  (select verdict::text from public.submit_assignment_answer(
    current_setting('ainigma_grading_test.assignment_id')::uuid,
    repeat('x', 129), 'grading-invalid-format', 'required')),
  'invalid_format', 'invalid-format submissions consume the remaining budget'
);
select extensions.throws_ok(
  $$select public.submit_assignment_answer(
    current_setting('ainigma_grading_test.assignment_id')::uuid,
    'letmein', 'grading-correct-locked-out', 'required')$$,
  'PT429', 'assignment_request_rate_limited',
  'a new correct answer is also blocked during lockout, preventing a guessing oracle'
);
select extensions.is(
  (select submission_id::text from public.submit_assignment_answer(
    current_setting('ainigma_grading_test.assignment_id')::uuid,
    '  letmein  ', 'grading-correct-1', 'required')),
  current_setting('ainigma_grading_test.correct_submission_id'),
  'a matching correct replay remains available during lockout'
);
select pg_temp.test_reset_authentication();
select extensions.is(
  (select count(*)::integer from private.assignment_submissions
    where profile_id = current_setting('ainigma_grading_test.member_a_profile_id')::uuid
      and assignment_id = current_setting('ainigma_grading_test.assignment_id')::uuid),
  5, 'all five graded attempts persist without duplicates from retries or throttled requests'
);
select pg_temp.test_authenticate_as(pg_temp.test_auth_user_id('multiCourseLearner'));
select extensions.throws_ok(
  $$select public.submit_assignment_answer(
    current_setting('ainigma_grading_test.assignment_id')::uuid,
    '  letmein  ', 'grading-correct-1', 'required')$$,
  'PT409', 'assignment_generation_required',
  'another student in the same course cannot use the original student generation or retry'
);

select pg_temp.test_reset_authentication();
select extensions.throws_ok(
  $$update private.assignment_submissions
  set points_awarded_numerator = points_awarded_numerator + 1
  where submission_id = current_setting('ainigma_grading_test.correct_submission_id')::uuid$$,
  '55000',
  null,
  'submission verdicts are append-only'
);
select extensions.throws_ok(
  $$delete from private.assignment_grading_events
  where profile_id = current_setting('ainigma_grading_test.member_a_profile_id')::uuid
    and assignment_id = current_setting('ainigma_grading_test.assignment_id')::uuid$$,
  '55000',
  null,
  'grading award evidence is append-only'
);

select pg_temp.test_authenticate_as(pg_temp.test_auth_user_id('memberCourseB'));
select extensions.throws_ok(
  $$select * from public.get_my_assignment_progress('test-course-a-test-course-a-local', 'grading-one')$$,
  'PT404',
  'assignment_not_found',
  'a learner in another offering cannot read assignment grading progress'
);
select extensions.throws_ok(
  $$select * from public.submit_assignment_answer(
    current_setting('ainigma_grading_test.assignment_id')::uuid,
    'letmein',
    'grading-cross-offering',
    'required'
  )$$,
  'PT404',
  'assignment_not_found',
  'a learner in another offering cannot submit to the assignment'
);

select pg_temp.test_reset_authentication();
set role ainigma_maintenance;
select private.transition_course_membership(
  current_setting('ainigma_grading_test.course_id')::uuid,
  current_setting('ainigma_grading_test.member_a_profile_id')::uuid,
  'learner',
  'revoked',
  current_setting('ainigma_grading_test.owner_profile_id')::uuid,
  'grading authorization test revoke'
);
select pg_temp.test_authenticate_as(pg_temp.test_auth_user_id('memberCourseA'));
select extensions.throws_ok(
  $$select * from public.get_my_course_progress('test-course-a-test-course-a-local')$$,
  'PT404',
  'course_not_found',
  'revoked learners cannot read course progress'
);
select extensions.throws_ok(
  $$select * from public.submit_assignment_answer(
    current_setting('ainigma_grading_test.assignment_id')::uuid,
    'letmein',
    'grading-revoked-replay',
    'required'
  )$$,
  'PT404',
  'assignment_not_found',
  'revoked learners cannot create or replay submissions'
);

select * from extensions.finish();
rollback;
