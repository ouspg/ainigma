begin;
\ir fixtures/toolkit.sql

select extensions.plan(16);

select t.executable_only_by(
  '{}',
  'no audited role may execute this routine',
  'vault.create_secret(text, text, text, uuid)'
);
select t.schemas_used_only_by('{}', 'no audited role may use this schema', 'vault');
select extensions.ok(
  exists (
    select 1
    from pg_indexes
    where schemaname = 'private'
      and tablename = 'assignment_submissions'
      and indexname = 'assignment_submissions_answer_retention_idx'
  ),
  'submission retention has a bounded-purge index');
select extensions.ok(
  not exists (
    select 1
    from information_schema.columns
    where table_schema = 'private'
      and table_name = 'assignment_score_events'
      and column_name in ('submitted_answer', 'normalized_answer', 'expected_answer')
  ),
  'durable scoring evidence contains no purgeable answer payload');

select t.remember('vault_secret_id',
  vault.create_secret(
    'retention-test-pepper',
    'ainigma-retention-test',
    'temporary test secret',
    null
  )::text);
select t.remember('pepper_key_id',
  t.value('ainigma_maintenance', $$select private.register_assignment_verifier_pepper(t.id('vault_secret_id'))::text$$));
select t.remember('version_id', fixture ->> 'version_id')
from t.rows('ainigma_publisher', $$select * from t.register_assignment_fixture('retention-one')$$) as fixture;
select t.act('ainigma_publisher',
  $$select t.register_subpart_fixture('retention-one', 'answer', t.id('version_id'))$$);
select t.act('ainigma_publisher',
  $$select t.register_shared_verifier_fixture(
    'retention-one', 'answer', t.id('version_id'), t.id('pepper_key_id')
  )$$);
select t.is('ainigma_publisher',
  $$select private.publish_course_release_assignments(
    t.release_id('a'), (t.fixture_manifests(array['retention-one'])).release
  )$$,
  1, 'retention fixture is pinned to the current course release');
select t.act('ainigma_publisher',
  $$select private.publish_course_offering_assignments(
    t.offering('a'), (t.fixture_manifests(array['retention-one'])).offering
  )$$);

select t.remember('assignment_id', t.assignment_id('retention-one')::text);
select t.remember('participant_profile_id', t.profile('memberCourseA')::text);
select t.act('memberCourseA',
  $$select public.request_assignment_generation(
    t.id('assignment_id'), t.assignment_version('retention-one'), 'retention-generation-1'
  )$$);
select t.remember('submission_id',
  t.value('memberCourseA', $$select submission_id::text
  from public.submit_assignment_answer(
    t.id('assignment_id'), 'keep-me', 'retention-submission-1', 'answer'
  )$$));
select t.is('memberCourseA',
  $$select verdict
  from public.submit_assignment_answer(
    t.id('assignment_id'), 'keep-me', 'retention-submission-1', 'answer'
  )$$,
  'correct', 'retention fixture has a successful submission');
-- Make only this fixture eligible for purge without weakening the production
-- append-only trigger in the resulting schema.
alter table private.assignment_submissions disable trigger assignment_submissions_reject_mutation;
update private.assignment_submissions
set answer_retention_until = '2000-01-01T00:00:00Z'
where submission_id = t.id('submission_id');
alter table private.assignment_submissions enable trigger assignment_submissions_reject_mutation;
select t.is('ainigma_maintenance',
  $$select private.purge_assignment_submission_answers(100)$$, 1,
  'the maintenance purge deletes the expired raw answer payload');
select t.is('ainigma_maintenance',
  $$select private.purge_assignment_submission_answers(100)$$, 0,
  'a repeated retention purge is idempotent');
select t.row_count('private.assignment_submission_answers',
  jsonb_build_object('submission_id', t.id('submission_id')), 0,
  'raw and normalized answer data are gone after retention');
select t.row_count('private.assignment_submissions',
  jsonb_build_object('submission_id', t.id('submission_id')), 1,
  'immutable submission verdict evidence survives answer purge');
select t.row_count('private.assignment_score_events',
  jsonb_build_object('profile_id', t.id('participant_profile_id'), 'assignment_id', t.id('assignment_id')),
  1, 'append-only solve evidence survives answer purge');
select t.row_count('private.assignment_subpart_progress',
  jsonb_build_object('profile_id', t.id('participant_profile_id'), 'assignment_id', t.id('assignment_id')),
  1, 'verified progress survives answer purge');
select t.is('memberCourseA',
  $$select submission_id::text
  from public.submit_assignment_answer(
    t.id('assignment_id'), 'keep-me', 'retention-submission-1', 'answer'
  )$$,
  t.ref('submission_id'), 'idempotent replay works after the raw answer has been purged');
-- Include seeded keys so this test does not depend on the local database's
-- pepper inventory. The transaction rolls all retirements back.
update private.assignment_verifier_peppers
set status = 'retired',
    retired_at = clock_timestamp()
where status = 'active';
select t.is('memberCourseA',
  $$select submission_id::text
  from public.submit_assignment_answer(
    t.id('assignment_id'), 'keep-me', 'retention-submission-1', 'answer'
  )$$,
  t.ref('submission_id'), 'historical fingerprint replay still works after pepper retirement');
select t.denied('memberCourseA',
  $$select * from public.submit_assignment_answer(
    t.id('assignment_id'), 'new-answer', 'retention-new-submission', 'answer'
  )$$,
  'PT503', 'submission_fingerprint_unavailable',
  'new submissions require an active fingerprint pepper');
select t.denied('ainigma_maintenance',
  $$select private.purge_assignment_submission_answers(0)$$, 'PT400',
  'invalid_retention_batch_size', 'retention batches reject an invalid size');
select * from extensions.finish();
rollback;