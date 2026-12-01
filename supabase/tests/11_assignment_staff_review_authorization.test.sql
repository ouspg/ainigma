begin;
\ir fixtures/toolkit.sql

select extensions.plan(19);

select extensions.ok(
  pg_get_function_result(
    'public.list_offering_assignment_scores(text, text, bigint, integer)'::regprocedure
  ) not ilike '%submitted_answer%'
    and pg_get_function_result(
      'public.list_offering_assignment_submissions(text, text, timestamptz, uuid, integer)'::regprocedure
    ) not ilike '%submitted_answer%'
    and pg_get_function_result(
      'public.list_offering_assignment_submissions(text, text, timestamptz, uuid, integer)'::regprocedure
    ) not ilike '%verifier%',
  'staff review result types contain no raw answer or verifier fields');

select t.remember('vault_secret_id',
  vault.create_secret(
    'staff-review-test-pepper',
    'ainigma-staff-review-test',
    'temporary test secret',
    null
  )::text);
select t.remember('pepper_key_id',
  t.value('ainigma_maintenance', $$select private.register_assignment_verifier_pepper(t.id('vault_secret_id'))::text$$));
select t.remember('definition_id', fixture ->> 'definition_id'),
  t.remember('version_id', fixture ->> 'version_id')
from t.rows('ainigma_publisher', $$select * from t.register_assignment_fixture('staff-review-one')$$) as fixture;
select t.remember('subpart_id',
  t.value('ainigma_publisher', $$select t.register_subpart_fixture('staff-review-one', 'answer', t.id('version_id'))::text$$));
select t.remember('verifier_id',
  t.value('ainigma_publisher', $$select t.register_shared_verifier_fixture(
      'staff-review-one', 'answer', t.id('version_id'), t.id('pepper_key_id')
    )::text$$));
select t.is('ainigma_publisher',
  $$select t.ref('definition_id') <> ''
  and t.ref('version_id') <> ''
  and t.ref('subpart_id') <> ''
  and t.ref('verifier_id') <> ''$$,
  true, 'publisher creates the staff-review fixture without exposing expected answers');
select t.is('ainigma_publisher',
  $$select private.publish_track_release_assignments(
    t.release_id('a'), (t.fixture_manifests(array['staff-review-one'])).release
  )$$,
  1, 'staff-review version is pinned into the track release');
select t.is('ainigma_publisher',
  $$select private.publish_offering_assignments(
    t.offering('a'), (t.fixture_manifests(array['staff-review-one'])).offering
  )$$,
  1, 'staff-review assignment is published into one offering');

select t.remember('assignment_id', t.assignment_id('staff-review-one')::text);
select t.remember('offering_id', t.offering_id('a')::text);
select t.remember('participant_profile_id', t.profile('memberCourseA')::text);
select t.remember('owner_profile_id', t.profile('owner')::text);
select t.remember('instructor_profile_id', t.profile('instructor')::text);
select t.act('memberCourseA',
  $$select public.request_assignment_generation(
    t.id('assignment_id'), t.assignment_version('staff-review-one'), 'staff-generation-1'
  )$$);
select t.is('memberCourseA',
  $$select verdict
  from public.submit_assignment_answer(
    t.id('assignment_id'), 'wrong-answer', 'staff-submission-wrong', 'answer'
  )$$,
  'incorrect', 'staff review fixture records an incorrect attempt');
select t.is('memberCourseA',
  $$select verdict
  from public.submit_assignment_answer(
    t.id('assignment_id'), ' letmein ', 'staff-submission-correct', 'answer'
  )$$,
  'correct', 'staff review fixture records a successful attempt');
select t.remember('solve_event_id',
  (
    select source_score_event_id::text
    from private.assignment_subpart_progress
    where assignment_id = t.id('assignment_id')
  ));
select t.returns('owner',
  $$select earned_points_numerator || '/' || earned_points_denominator as points,
    profile_id,
    score_event_id
  from public.list_offering_assignment_scores(t.offering('a'), 'staff-review-one', null, 10)$$,
  jsonb_build_object('points', '5/1', 'profile_id', t.id('participant_profile_id'), 'score_event_id', t.ref('solve_event_id')::bigint),
  'the owner reviews exactly one verified subpart, with points, participant and audited event cursor');
select t.is('owner',
  $$select count(*)::integer
  from public.list_offering_assignment_scores(
    t.offering('a'), 'staff-review-one', t.ref('solve_event_id')::bigint, 10
  )$$,
  0, 'grade review cursor excludes the already returned event');
select t.denied('owner',
  $$select * from public.list_offering_assignment_scores(t.offering('a'), null, null, 101)$$, 'PT400',
  'invalid_page_limit', 'staff grade review enforces a bounded page size');
select t.is('owner',
  $$select count(*)::integer
  from public.list_offering_assignment_submissions(
    t.offering('a'), 'staff-review-one', null, null, 10
  )$$,
  2, 'offering owner can review all immutable submission verdicts');
select t.is('owner',
  $$select verdict
  from public.list_offering_assignment_submissions(t.offering('a'), 'staff-review-one', null, null, 1)$$,
  'correct', 'submission review orders newest attempts first');
select t.remember('latest_submitted_at',
  t.value('owner', $$select submitted_at::text
  from public.list_offering_assignment_submissions(t.offering('a'), 'staff-review-one', null, null, 1)$$));
select t.remember('latest_submission_id',
  t.value('owner', $$select submission_id::text
  from public.list_offering_assignment_submissions(t.offering('a'), 'staff-review-one', null, null, 1)$$));
select t.is('owner',
  $$select count(*)::integer
  from public.list_offering_assignment_submissions(
    t.offering('a'), 'staff-review-one', t.ref('latest_submitted_at')::timestamptz,
    t.id('latest_submission_id'), 10
  )$$,
  1, 'submission review cursor returns the next older verdict only');
select t.denied('owner',
  $$select * from public.list_offering_assignment_submissions(t.offering('a'), null, null, null, 0)$$,
  'PT400', 'invalid_page_limit', 'staff submission review enforces a bounded page size');
select t.is('instructor',
  $$select count(*)::integer
  from public.list_offering_assignment_scores(t.offering('a'), 'staff-review-one', null, 10)$$,
  1, 'an instructor can review grades in the same offering');
select t.is('instructor',
  $$select count(*)::integer
  from public.list_offering_assignment_submissions(
    t.offering('a'), 'staff-review-one', null, null, 10
  )$$,
  2, 'an instructor can review submissions in the same offering');
select t.denied('memberCourseA',
  $$select * from public.list_offering_assignment_scores(t.offering('a'), 'staff-review-one', null, 10)$$,
  'PT404', 'offering_not_found', 'participants cannot use the staff grade review boundary');
select t.denied('memberCourseA',
  $$select * from public.list_offering_assignment_submissions(
    t.offering('a'), 'staff-review-one', null, null, 10
  )$$,
  'PT404', 'offering_not_found', 'participants cannot use the staff submission review boundary');
select t.denied('memberCourseB',
  $$select * from public.list_offering_assignment_scores(t.offering('a'), 'staff-review-one', null, 10)$$,
  'PT404', 'offering_not_found', 'staff review cannot cross an offering boundary');
select t.act('ainigma_maintenance',
  $$select private.transition_offering_membership(
    t.id('offering_id'), t.id('instructor_profile_id'), 'instructor', 'revoked',
    t.id('owner_profile_id'), 'staff review authorization test revoke'
  )$$);
select t.denied('instructor',
  $$select * from public.list_offering_assignment_scores(t.offering('a'), 'staff-review-one', null, 10)$$,
  'PT404', 'offering_not_found', 'revoked staff membership cannot continue reviewing grades');

select * from extensions.finish();
rollback;