begin;
\ir fixtures/toolkit.sql

select extensions.plan(26);

select t.remember('static_definition_id', result ->> 'definition_id'),
  t.remember('static_version_id', result ->> 'version_id')
from t.rows(
  'ainigma_publisher',
  $$select * from t.register_assignment_fixture('static-one')$$
) as result;
select t.act('ainigma_publisher',
  $$select t.register_subpart_fixture('static-one', 'bookmark', t.id('static_version_id'))$$);
select t.remember('static_answer_subpart_id',
  t.value('ainigma_publisher', $$select t.register_subpart_fixture('static-one', 'answer', t.id('static_version_id'))::text$$));

select t.remember('artifact_version_id', result ->> 'version_id')
from t.rows(
  'ainigma_publisher',
  $$select * from t.register_assignment_fixture('artifact-one')$$
) as result;
select t.act('ainigma_publisher',
  $$select t.register_subpart_fixture('artifact-one', 'answer', t.id('artifact_version_id'))$$);

select t.remember('instance_version_id', result ->> 'version_id')
from t.rows(
  'ainigma_publisher',
  $$select * from t.register_assignment_fixture('instance-one')$$
) as result;
select t.act('ainigma_publisher',
  $$select t.register_subpart_fixture('instance-one', 'answer', t.id('instance_version_id'))$$);

select t.remember('expired_version_id', result ->> 'version_id')
from t.rows(
  'ainigma_publisher',
  $$select * from t.register_assignment_fixture('expired-one')$$
) as result;
select t.act('ainigma_publisher',
  $$select t.register_subpart_fixture('expired-one', 'answer', t.id('expired_version_id'))$$);

select t.is('ainigma_publisher',
  $$select private.publish_course_release_assignments(
    t.release_id('a'),
    (t.fixture_manifests(array['static-one', 'artifact-one', 'instance-one', 'expired-one'])).release
  )$$,
  4, 'publisher maps every generation backend fixture into the release');
select t.is('ainigma_publisher',
  $$select private.publish_course_offering_assignments(
    t.offering('a'),
    (t.fixture_manifests(array['static-one', 'artifact-one', 'instance-one', 'expired-one'])).offering
  )$$,
  4, 'publisher creates four offering-specific assignments');
select t.remember('static_assignment_id', t.assignment_id('static-one')::text);
select t.remember('artifact_assignment_id', t.assignment_id('artifact-one')::text);
select t.remember('instance_assignment_id', t.assignment_id('instance-one')::text);
select t.remember('expired_assignment_id', t.assignment_id('expired-one')::text);
select t.remember('member_a_profile_id', t.profile('memberCourseA')::text);
select t.remember('member_b_profile_id', t.profile('memberCourseB')::text);
select t.remember('owner_profile_id', t.profile('owner')::text);
select t.remember('course_id', t.course_id('a')::text);
select t.remember('static_generation_id',
  t.value('memberCourseA', $$select generation_id::text
  from public.request_assignment_generation(
    t.id('static_assignment_id'), t.assignment_version('static-one'), 'generation-static-1'
  )$$));
select t.is('memberCourseA',
  $$select status
  from public.request_assignment_generation(
    t.id('static_assignment_id'), t.assignment_version('static-one'), 'generation-static-1'
  )$$,
  'ready', 'a static generation completes immediately');
select t.returns('memberCourseA',
  $$select current_generation_id is not null and pending_generation_id is null as value_1,
    current_status,
    started_at is not null and not generation_locked as value_3
  from public.get_my_assignment_generation(t.id('static_assignment_id'))$$,
  jsonb_build_object('value_1', true, 'current_status', 'ready', 'value_3', true),
  'the static generation occupies the current slot; the generation summary reports ready status; creating a generation records activity without locking it');

select t.remember('replay_generation_id',
  t.value('memberCourseA', $$select generation_id::text
  from public.request_assignment_generation(
    t.id('static_assignment_id'), t.assignment_version('static-one'), 'generation-static-1'
  )$$));
select t.is('memberCourseA',
  $$select t.ref('replay_generation_id')$$, t.ref('static_generation_id'),
  'matching generation retries return the original generation');
select t.denied('memberCourseA',
  $$select * from public.request_assignment_generation(
    t.id('static_assignment_id'), '2.0.0', 'generation-static-1'
  )$$,
  'PT409', 'generation_idempotency_conflict',
  'reusing a generation key with a different version is rejected');
select t.denied('memberCourseA',
  $$select * from public.request_assignment_generation(
    t.id('static_assignment_id'), '2.0.0', 'generation-static-stale'
  )$$,
  'PT409', 'assignment_version_mismatch',
  'a generation request cannot select a stale assignment version');

select t.remember('replacement_generation_id',
  t.value('memberCourseA', $$select generation_id::text
  from public.request_assignment_generation(
    t.id('static_assignment_id'), t.assignment_version('static-one'), 'generation-static-2'
  )$$));
select t.is('memberCourseA',
  $$select current_status
  from public.get_my_assignment_generation(t.id('static_assignment_id'))$$,
  'ready', 'a completed static replacement is promoted atomically');
select t.row_count('private.assignment_generations',
  jsonb_build_object('profile_id', t.id('member_a_profile_id'), 'assignment_id', t.id('static_assignment_id'), 'status', 'superseded'),
  1, 'the previous current generation is retained as superseded history');
select t.row_count('private.assignment_generations',
  jsonb_build_object('profile_id', t.id('member_a_profile_id'), 'assignment_id', t.id('static_assignment_id'), 'slot', 'current'),
  1, 'database uniqueness leaves one current generation');
select t.remember('artifact_generation_id',
  t.value('memberCourseA', $$select generation_id::text
  from public.request_assignment_generation(
    t.id('artifact_assignment_id'), t.assignment_version('artifact-one'), 'generation-artifact-1'
  )$$));
select t.returns('memberCourseA',
  $$select pending_status,
    pending_backend
  from public.get_my_assignment_generation(t.id('artifact_assignment_id'))$$,
  jsonb_build_object('pending_status', 'pending', 'pending_backend', 'artifact'),
  'artifact generation remains pending for orchestration; pending generation summary exposes only its backend contract');
select t.denied('memberCourseA',
  $$select * from public.request_assignment_generation(
    t.id('artifact_assignment_id'), t.assignment_version('artifact-one'), 'generation-artifact-2'
  )$$,
  'PT409', 'generation_already_pending',
  'a second replacement cannot create a parallel pending generation');

-- Model a terminal initial build failure: participants still need a retry path.

update private.assignment_generations
set status = 'failed', slot = null, failed_at = clock_timestamp(),
    terminal_reason = 'test build failure'
where generation_id = t.id('artifact_generation_id');
select t.is('memberCourseA',
  $$select status::text from public.request_assignment_generation(
    t.id('artifact_assignment_id'), t.assignment_version('artifact-one'),
    'generation-artifact-retry'
  )$$,
  'pending', 'a failed initial artifact build can be retried by its participant');

select t.remember('instance_generation_id',
  t.value('memberCourseA', $$select generation_id::text
  from public.request_assignment_generation(
    t.id('instance_assignment_id'), t.assignment_version('instance-one'), 'generation-instance-1'
  )$$));
select t.is('memberCourseA',
  $$select pending_status
  from public.get_my_assignment_generation(t.id('instance_assignment_id'))$$,
  'pending', 'instance generation requests use the same durable pending contract');
select t.denied('memberCourseA',
  $$select * from public.request_assignment_generation(
    t.id('expired_assignment_id'), t.assignment_version('expired-one'), 'generation-expired-1'
  )$$,
  'PT409', 'assignment_deadline_closed', 'generation requests use the effective database deadline');
select t.act('ainigma_function_owner',
  $$update private.assignment_participant_states as state
  set generation_locked_at = clock_timestamp()
  where state.profile_id = t.id('member_a_profile_id')
    and state.assignment_id = t.id('static_assignment_id')$$);
select t.denied('memberCourseA',
  $$select * from public.request_assignment_generation(
    t.id('static_assignment_id'), t.assignment_version('static-one'), 'generation-static-locked'
  )$$,
  'PT409', 'assignment_generation_locked', 'generation lock prevents new generation requests');
select t.is('memberCourseA',
  $$select generation_id::text
  from public.request_assignment_generation(
    t.id('static_assignment_id'), t.assignment_version('static-one'), 'generation-static-1'
  )$$,
  t.ref('static_generation_id'), 'matching replay remains available after generation lock');
select t.denied('ainigma_function_owner',
  $$insert into private.assignment_bookmarks (
    profile_id,
    assignment_id,
    course_id,
    course_definition_release_id,
    assignment_definition_id,
    assignment_version_id,
    subpart_id,
    subpart_key,
    completed
  ) values (
    t.id('member_a_profile_id'),
    t.id('static_assignment_id'),
    t.id('course_id'),
    t.release_id('a'),
    t.id('static_definition_id'),
    t.id('static_version_id'),
    t.id('static_answer_subpart_id'),
    'answer',
    true
  )$$,
  '23514', 'bookmark_subpart_required',
  'the database trigger rejects answer rows masquerading as bookmarks');
select t.is('memberCourseA',
  $$select completed
  from public.set_my_assignment_bookmark(
    t.offering('a'), 'static-one', t.assignment_version('static-one'), 'bookmark', true
  )$$,
  true, 'a participant can complete a bookmark subpart');
select t.is('memberCourseA',
  $$select completed
  from public.set_my_assignment_bookmark(
    t.offering('a'), 'static-one', t.assignment_version('static-one'), 'bookmark', false
  )$$,
  false, 'a participant can uncomplete a bookmark without changing grades');
select t.denied('memberCourseA',
  $$select * from public.set_my_assignment_bookmark(
    t.offering('a'), 'static-one', t.assignment_version('static-one'), 'answer', true
  )$$,
  'PT404', 'assignment_not_found', 'answer subparts are not accepted by the bookmark API');
select extensions.is(
  (select jsonb_build_object('completed', completed)
  from private.assignment_bookmarks as bookmark
   where bookmark.profile_id = t.id('member_a_profile_id')
     and bookmark.assignment_id = t.id('static_assignment_id')),
  jsonb_build_object('completed', false),
  'bookmark updates keep exactly one durable row, reflecting the latest toggle');
select t.denied('memberCourseB',
  $$select * from public.set_my_assignment_bookmark(
    t.offering('a'), 'static-one', t.assignment_version('static-one'), 'bookmark', true
  )$$,
  'PT404', 'assignment_not_found', 'a participant in another offering cannot create this bookmark');
select t.denied('memberCourseB',
  $$select * from public.get_my_assignment_generation(t.id('static_assignment_id'))$$, 'PT404',
  'assignment_not_found', 'a participant in another offering cannot read this generation');
select t.act('ainigma_maintenance',
  $$select private.transition_course_membership(
    t.id('course_id'), t.id('member_a_profile_id'), 'participant', 'revoked', t.id('owner_profile_id'),
    'generation authorization test'
  )$$);
select t.denied('memberCourseA',
  $$select * from public.request_assignment_generation(
    t.id('static_assignment_id'), t.assignment_version('static-one'), 'generation-static-1'
  )$$,
  'PT404', 'assignment_not_found', 'revoked participants cannot replay or create generations');
select t.denied('memberCourseA',
  $$select * from public.set_my_assignment_bookmark(
    t.offering('a'), 'static-one', t.assignment_version('static-one'), 'bookmark', true
  )$$,
  'PT404', 'assignment_not_found', 'revoked participants cannot change bookmarks');

select * from extensions.finish();
rollback;