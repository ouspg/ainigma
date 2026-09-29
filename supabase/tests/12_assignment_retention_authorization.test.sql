begin;
\ir fixtures/seed_identities.inc

create extension if not exists pgtap with schema extensions;
grant usage on schema extensions to ainigma_function_owner, ainigma_maintenance, ainigma_publisher;
grant ainigma_maintenance to postgres;

select extensions.plan(17);

select extensions.ok(
  has_function_privilege(
    'ainigma_maintenance',
    'private.purge_assignment_submission_answers(integer)',
    'EXECUTE'
  ),
  'runtime maintenance can call the bounded answer-retention purge'
);
select extensions.ok(
  not has_function_privilege(
    'authenticated',
    'private.purge_assignment_submission_answers(integer)',
    'EXECUTE'
  )
    and not has_function_privilege(
      'ainigma_artifact_builder',
      'private.purge_assignment_submission_answers(integer)',
      'EXECUTE'
    )
    and not has_table_privilege(
      'ainigma_maintenance',
      'private.assignment_submission_answers',
      'DELETE'
    ),
  'retention authority is not exposed as direct table or learner access'
);
select extensions.ok(
  exists (
    select 1
    from pg_indexes
    where schemaname = 'private'
      and tablename = 'assignment_submissions'
      and indexname = 'assignment_submissions_answer_retention_idx'
  ),
  'submission retention has a bounded-purge index'
);
select extensions.ok(
  not exists (
    select 1
    from information_schema.columns
    where table_schema = 'private'
      and table_name = 'assignment_grading_events'
      and column_name in ('submitted_answer', 'normalized_answer', 'expected_answer')
  ),
  'durable grading evidence contains no purgeable answer payload'
);
select extensions.ok(
  not has_function_privilege(
    'authenticated',
    'vault.create_secret(text, text, text, uuid)',
    'EXECUTE'
  )
    and not has_schema_privilege('authenticated', 'vault', 'USAGE'),
  'retention callers do not gain Vault access'
);

select set_config(
  'ainigma_retention_test.vault_secret_id',
  vault.create_secret(
    'retention-test-pepper',
    'ainigma-retention-test',
    'temporary test secret',
    null
  )::text,
  true
);
set local role ainigma_maintenance;
select set_config(
  'ainigma_retention_test.pepper_key_id',
  private.register_assignment_verifier_pepper(
    current_setting('ainigma_retention_test.vault_secret_id')::uuid
  )::text,
  true
);
select pg_temp.test_reset_authentication();

set local role ainigma_publisher;
select set_config(
  'ainigma_retention_test.definition_id',
  private.register_assignment_definition('test-course-a', 'retention-one')::text,
  true
);
select set_config(
  'ainigma_retention_test.version_id',
  private.register_assignment_version(
    current_setting('ainigma_retention_test.definition_id')::uuid,
    '1.0.0',
    'static',
    3,
    1,
    '{}'::private.assignment_capability[],
    '{}'::jsonb,
    null
  )::text,
  true
);
select private.register_assignment_version_subpart(
  current_setting('ainigma_retention_test.version_id')::uuid,
  'answer',
  'learner_answer',
  3,
  true,
  'exact-v1',
  'shared',
  128
);
select private.register_shared_assignment_verifier(
  current_setting('ainigma_retention_test.version_id')::uuid,
  'answer',
  'keep-me',
  current_setting('ainigma_retention_test.pepper_key_id')::uuid
);
select extensions.is(
  private.publish_course_release_assignments(
    pg_temp.test_course_release_id('test-course-a-local'),
    jsonb_build_array(jsonb_build_object(
      'assignment_key', 'retention-one',
      'assignment_version', '1.0.0'
    ))
  ),
  1,
  'retention fixture is pinned to the current course release'
);
select pg_temp.test_reset_authentication();
set local role ainigma_publisher;
select private.publish_course_offering_assignments(
  'test-course-a-test-course-a-local',
  jsonb_build_array(jsonb_build_object(
    'assignment_key', 'retention-one',
    'group_key', 'retention-week',
    'submission_deadline', '2099-01-01T00:00:00Z'
  ))
);
select pg_temp.test_reset_authentication();

select set_config(
  'ainigma_retention_test.assignment_id',
  (
    select assignment.id::text
    from private.assignments as assignment
    where assignment.assignment_key = 'retention-one'
  ),
  true
);
select set_config(
  'ainigma_retention_test.learner_profile_id',
  (
    select link.profile_id::text
    from private.auth_user_links as link
    where link.auth_user_id = pg_temp.test_auth_user_id('memberCourseA')
  ),
  true
);

select pg_temp.test_authenticate_as(pg_temp.test_auth_user_id('memberCourseA'));
select public.request_assignment_generation(
  current_setting('ainigma_retention_test.assignment_id')::uuid,
  '1.0.0',
  'retention-generation-1'
);
select set_config(
  'ainigma_retention_test.submission_id',
  (
    select submission_id::text
    from public.submit_assignment_answer(
      current_setting('ainigma_retention_test.assignment_id')::uuid,
      'keep-me',
      'retention-submission-1',
      'answer'
    )
  ),
  true
);
select extensions.is(
  (
    select verdict
    from public.submit_assignment_answer(
      current_setting('ainigma_retention_test.assignment_id')::uuid,
      'keep-me',
      'retention-submission-1',
      'answer'
    )
  ),
  'correct',
  'retention fixture has a successful submission'
);

select pg_temp.test_reset_authentication();
-- Make only this fixture eligible for purge without weakening the production
-- append-only trigger in the resulting schema.
alter table private.assignment_submissions disable trigger assignment_submissions_reject_mutation;
update private.assignment_submissions
set answer_retention_until = '2000-01-01T00:00:00Z'
where submission_id = current_setting('ainigma_retention_test.submission_id')::uuid;
alter table private.assignment_submissions enable trigger assignment_submissions_reject_mutation;

set role ainigma_maintenance;
select extensions.is(
  private.purge_assignment_submission_answers(100),
  1,
  'the maintenance purge deletes the expired raw answer payload'
);
select extensions.is(
  private.purge_assignment_submission_answers(100),
  0,
  'a repeated retention purge is idempotent'
);
select pg_temp.test_reset_authentication();
select extensions.is(
  (
    select count(*)::integer
    from private.assignment_submission_answers
    where submission_id = current_setting('ainigma_retention_test.submission_id')::uuid
  ),
  0,
  'raw and normalized answer data are gone after retention'
);
select extensions.is(
  (
    select count(*)::integer
    from private.assignment_submissions
    where submission_id = current_setting('ainigma_retention_test.submission_id')::uuid
  ),
  1,
  'immutable submission verdict evidence survives answer purge'
);
select extensions.is(
  (
    select count(*)::integer
    from private.assignment_grading_events as event_row
    where event_row.profile_id = current_setting('ainigma_retention_test.learner_profile_id')::uuid
      and event_row.assignment_id = current_setting('ainigma_retention_test.assignment_id')::uuid
  ),
  1,
  'append-only award evidence survives answer purge'
);
select extensions.is(
  (
    select count(*)::integer
    from private.assignment_subpart_progress as progress
    where progress.profile_id = current_setting('ainigma_retention_test.learner_profile_id')::uuid
      and progress.assignment_id = current_setting('ainigma_retention_test.assignment_id')::uuid
  ),
  1,
  'verified progress survives answer purge'
);

select pg_temp.test_authenticate_as(pg_temp.test_auth_user_id('memberCourseA'));
select extensions.is(
  (
    select submission_id::text
    from public.submit_assignment_answer(
      current_setting('ainigma_retention_test.assignment_id')::uuid,
      'keep-me',
      'retention-submission-1',
      'answer'
    )
  ),
  current_setting('ainigma_retention_test.submission_id'),
  'idempotent replay works after the raw answer has been purged'
);
select pg_temp.test_reset_authentication();
-- Include seeded keys so this test does not depend on the local database's
-- pepper inventory. The transaction rolls all retirements back.
update private.assignment_verifier_peppers
set status = 'retired',
    retired_at = clock_timestamp()
where status = 'active';
select pg_temp.test_authenticate_as(pg_temp.test_auth_user_id('memberCourseA'));
select extensions.is(
  (
    select submission_id::text
    from public.submit_assignment_answer(
      current_setting('ainigma_retention_test.assignment_id')::uuid,
      'keep-me',
      'retention-submission-1',
      'answer'
    )
  ),
  current_setting('ainigma_retention_test.submission_id'),
  'historical fingerprint replay still works after pepper retirement'
);
select extensions.throws_ok(
  $$select * from public.submit_assignment_answer(
    current_setting('ainigma_retention_test.assignment_id')::uuid,
    'new-answer',
    'retention-new-submission',
    'answer'
  )$$,
  'PT503',
  'submission_fingerprint_unavailable',
  'new submissions require an active fingerprint pepper'
);
select pg_temp.test_reset_authentication();
set role ainigma_maintenance;
select extensions.throws_ok(
  $$select private.purge_assignment_submission_answers(0)$$,
  'PT400',
  'invalid_retention_batch_size',
  'retention batches reject an invalid size'
);
select * from extensions.finish();
rollback;
